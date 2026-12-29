//! Gateway session ownership, heartbeat supervision and bounded dispatch delivery.
use pc_model::GatewayPayload;
use pc_model::locks::LockRecover;
use pc_transport::{
    GatewaySender, GatewaySocket, HttpHeader, TransportError, WsConnector, WsFrame,
};
use serde_json::{Value, json};
use std::{
    num::NonZeroU64,
    sync::{
        Arc, Mutex,
        atomic::{AtomicU64, Ordering},
    },
};
use tokio::{
    sync::{mpsc, watch},
    time::{Duration, timeout},
};

const MAX_PAYLOAD: usize = 64 * 1024 * 1024;
const HANDSHAKE_IDLE: Duration = Duration::from_secs(30);
const MAX_RESUME_ATTEMPTS: u8 = 3;
/// Consecutive opcode-9 invalid-session replies after which the loop stops and waits
/// for an explicit user retry. A local fuse, not a server limit: it counts resume and
/// fresh-session rejections alike, and only 60 s of proven readiness resets it.
const MAX_INVALID_SESSIONS: u32 = 3;
const STABLE_READY: Duration = Duration::from_secs(60);
const GATEWAY: &str = "wss://gateway.discord.gg/?v=9&encoding=json&compress=zstd-stream";
/// The `capabilities` bitfield the recorded desktop identify carried (2026-11-19; see
/// `pc_identity`). What the service derives from it is unverified.
const IDENTIFY_CAPABILITIES: u32 = 1_734_653;

/// Activity counters for the Diagnostics report: how this process presented itself to
/// the Gateway since launch. Process-lifetime only, never persisted.
static CONNECTS: AtomicU64 = AtomicU64::new(0);
static VOICE_STATE_UPDATES: AtomicU64 = AtomicU64::new(0);
static STREAM_STARTS: AtomicU64 = AtomicU64::new(0);
static STREAM_STOPS: AtomicU64 = AtomicU64::new(0);

/// A snapshot of [`gateway_activity`].
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct GatewayActivityCounters {
    /// Fresh identifies sent (resumes excluded).
    pub connects: u64,
    /// Voice-state updates actually written (-paced duplicates excluded).
    pub voice_state_updates: u64,
    pub stream_starts: u64,
    pub stream_stops: u64,
}

/// This process's Gateway activity since launch.
pub fn gateway_activity() -> GatewayActivityCounters {
    GatewayActivityCounters {
        connects: CONNECTS.load(Ordering::Relaxed),
        voice_state_updates: VOICE_STATE_UPDATES.load(Ordering::Relaxed),
        stream_starts: STREAM_STARTS.load(Ordering::Relaxed),
        stream_stops: STREAM_STOPS.load(Ordering::Relaxed),
    }
}

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Transport(#[from] TransportError),
    #[error("invalid gateway payload")]
    Protocol,
    #[error("gateway heartbeat not acknowledged")]
    Heartbeat,
    #[error("gateway requested reconnect")]
    Reconnect,
    #[error("gateway invalid session")]
    InvalidSession,
    #[error("gateway authentication rejected")]
    AuthInvalid,
    #[error("gateway rate limited")]
    RateLimited,
    #[error("gateway session expired")]
    SessionExpired,
    #[error("gateway configuration rejected: {0}")]
    Configuration(u16),
    #[error("gateway cancelled")]
    Cancelled,
}
/// Only for the publisher's op 18. No stream key or other identifying data.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StreamStart {
    Filtered,
    Written,
    WriteFailed,
}

#[derive(Debug)]
pub enum Event {
    StreamStart(StreamStart),
    Connecting {
        resuming: bool,
    },
    Ready,
    Dispatch(GatewayPayload),
    Disconnected,
    SessionInvalid,
    /// FIFO after READY/RESUMED: the consumer answers `Ok` only once both projections
    /// hold that READY. Ready-gated sends stay closed until then; a failed projection
    /// ends the connection instead of opening them on undecodable state.
    ProjectionReady(tokio::sync::oneshot::Sender<Result<(), ()>>),
}
#[derive(Default)]
struct HeartbeatState {
    seq: Option<u64>,
    awaiting_ack: bool,
    /// QoS reasons (foregrounded | rtc_connected) accumulated since the last packet.
    reported: u8,
    /// Reasons observed at the last observation, reported by the next packet.
    next: Option<u8>,
    /// The heartbeat session this connection has already announced in opcode 41.
    announced: Option<String>,
}
#[derive(Default)]
struct Resume {
    id: Option<String>,
    url: Option<String>,
    seq: Option<u64>,
    attempts_without_ready: u8,
    /// When the current connection last proved ready (projection confirmed). Only a
    /// connection that stays ready this long resets the invalid-session budget.
    ready_since: Option<tokio::time::Instant>,
}

/// An explicit voice-state update. A guild call names its guild; a direct-message
/// call leaves `guild_id` empty and names only the channel. IDs cannot be zero.
/// `self_video` always rides `op: 4` (defaulting to false). `self_stream` is only
/// emitted when explicitly true; Go Live uses `op: 18`/`19`. When `call_connect` is
/// set on a direct-message join, `op: 13` (Call Connect) is sent right before `op: 4`.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct VoiceCommand {
    pub guild_id: Option<NonZeroU64>,
    pub channel_id: Option<NonZeroU64>,
    pub self_mute: bool,
    pub self_deaf: bool,
    pub self_stream: bool,
    /// Included when the caller has negotiated a camera sender or is clearing one.
    pub self_video: Option<bool>,
    /// Syncs a direct-message call with `op: 13` immediately before sending `op: 4`.
    pub call_connect: bool,
    /// An ordered Discord stream action carried by the same gateway writer.
    pub stream: Option<StreamCommand>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct StreamTarget {
    pub guild: Option<NonZeroU64>,
    pub channel: NonZeroU64,
    pub owner: NonZeroU64,
}
impl StreamTarget {
    pub fn key(self) -> String {
        match self.guild {
            Some(guild) => format!("guild:{guild}:{}:{}", self.channel, self.owner),
            None => format!("call:{}:{}", self.channel, self.owner),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum StreamCommand {
    Start(StreamTarget),
    Watch(StreamTarget),
    Stop(StreamTarget),
}
impl From<StreamCommand> for VoiceCommand {
    fn from(stream: StreamCommand) -> Self {
        Self {
            stream: Some(stream),
            ..Self::default()
        }
    }
}

/// Creates a one-slot, latest-command-wins input. No command is sent on creation.
pub fn voice_commands() -> (
    watch::Sender<Option<VoiceCommand>>,
    watch::Receiver<Option<VoiceCommand>>,
) {
    watch::channel(None)
}

fn voice_payload(command: VoiceCommand) -> Value {
    match command.stream {
        Some(StreamCommand::Start(target)) => json!({"op":18,"d":{
            "type":if target.guild.is_some() {"guild"} else {"call"},
            "guild_id":target.guild.map(|id| id.to_string()),
            "channel_id":target.channel.to_string(),
            "preferred_region": null
        }}),
        Some(StreamCommand::Watch(target)) => json!({"op":20,"d":{"stream_key":target.key()}}),
        Some(StreamCommand::Stop(target)) => json!({"op":19,"d":{"stream_key":target.key()}}),
        None => {
            let mut payload = json!({"op":4,"d":{
                "guild_id":command.guild_id.map(|id| id.to_string()),
                "channel_id":command.channel_id.map(|id| id.to_string()),
                "self_mute":command.self_mute,
                "self_deaf":command.self_deaf,
                "self_video":command.self_video.unwrap_or(false)
            }});
            if command.self_stream {
                payload["d"]["self_stream"] = true.into();
            }
            payload
        }
    }
}

async fn send_voice_command(sender: &GatewaySender, command: VoiceCommand) -> Result<(), Error> {
    if command.call_connect
        && command.stream.is_none()
        && command.guild_id.is_none()
        && let Some(channel) = command.channel_id
    {
        timeout(
            Duration::from_secs(5),
            send(
                sender,
                json!({"op":13,"d":{"channel_id":channel.to_string()}}),
            ),
        )
        .await
        .map_err(|_| Error::Reconnect)??;
    }
    timeout(Duration::from_secs(5), send(sender, voice_payload(command)))
        .await
        .map_err(|_| Error::Reconnect)?
}

/// How long an identical stream watch is suppressed: re-watching the same stream in
/// a burst is one watch, not several.
const WATCH_DEDUPE_WINDOW: Duration = Duration::from_secs(2);

/// Pacing for outbound voice updates, applied where they are written. Callers above this
/// layer re-announce their full state on every UI sync, so the same voice-state update
/// can arrive repeatedly. Exact repeats are dropped here; a genuine change — joining a
/// different channel, toggling mute, restarting a stopped stream — always passes at
/// once. When the server itself drops our voice state (a moderator disconnect), the
/// caller resets the pacer (see [`VoicePacer::reset`]): the next join is then a fresh
/// command, not a repeat of the one the server discarded.
#[derive(Default)]
struct VoicePacer {
    last_voice_state: Option<VoiceCommand>,
    active_streams: Vec<String>,
    watched_streams: Vec<String>,
    last_watch: Option<(String, tokio::time::Instant)>,
}

impl VoicePacer {
    /// Forgets everything sent so far, as after the server discarded our voice state.
    fn reset(&mut self) {
        *self = Self::default();
    }

    /// Forgets the cached voice state if the server ended the direct-message call
    /// we last joined, so calling that channel again is not filtered as a repeat.
    fn call_deleted(&mut self, channel_id: u64) {
        if let Some(last) = self.last_voice_state
            && last.guild_id.is_none()
            && last.channel_id.map(NonZeroU64::get) == Some(channel_id)
        {
            self.reset();
        }
    }

    /// Forgets the cached voice state when our own `VOICE_STATE_UPDATE` shows the
    /// server disconnected us, moved us to another channel, or another device's
    /// session took over the call.
    fn own_voice_state_changed(&mut self, channel_id: Option<u64>, session_changed: bool) {
        let different_channel = self
            .last_voice_state
            .is_some_and(|last| last.channel_id.map(NonZeroU64::get) != channel_id);
        if channel_id.is_none() || session_changed || different_channel {
            self.reset();
        }
    }

    /// Forgets one stream the server ended (`STREAM_DELETE` naming its key),
    /// so a later start of the same key is a fresh stream, not a repeat of
    /// the dead one. Only that key's entries go: other streams, watches and
    /// the last voice-state update (mute/deafen/channel) are untouched.
    /// Returns whether the key was tracked as active or watched.
    fn stream_deleted(&mut self, key: &str) -> bool {
        let mut tracked = false;
        if let Some(position) = self.active_streams.iter().position(|u| u == key) {
            self.active_streams.remove(position);
            tracked = true;
        }
        if let Some(position) = self.watched_streams.iter().position(|u| u == key) {
            self.watched_streams.remove(position);
            tracked = true;
        }
        if self
            .last_watch
            .as_ref()
            .is_some_and(|(last, _)| last == key)
        {
            self.last_watch = None;
        }
        tracked
    }

    /// Whether `command` may be sent at `now`.
    fn allows(&mut self, command: &VoiceCommand, now: tokio::time::Instant) -> bool {
        match command.stream {
            Some(StreamCommand::Start(target)) => {
                let key = target.key();
                if self.active_streams.contains(&key) {
                    return false;
                }
                self.active_streams.push(key);
                true
            }
            Some(StreamCommand::Stop(target)) => {
                let key = target.key();
                if let Some(position) = self.active_streams.iter().position(|u| *u == key) {
                    self.active_streams.remove(position);
                    return true;
                }
                // Stopping a watch is a stop too: without this the viewer stays listed
                // as watching on the server while the app has already moved on.
                if let Some(position) = self.watched_streams.iter().position(|u| *u == key) {
                    self.watched_streams.remove(position);
                    if self
                        .last_watch
                        .as_ref()
                        .is_some_and(|(last, _)| *last == key)
                    {
                        self.last_watch = None;
                    }
                    return true;
                }
                false
            }
            Some(StreamCommand::Watch(target)) => {
                let key = target.key();
                if self.watched_streams.contains(&key)
                    && let Some((last, at)) = &self.last_watch
                    && *last == key
                    && now.duration_since(*at) < WATCH_DEDUPE_WINDOW
                {
                    return false;
                }
                if !self.watched_streams.contains(&key) {
                    self.watched_streams.push(key.clone());
                }
                self.last_watch = Some((key, now));
                true
            }
            None => {
                if self.last_voice_state == Some(*command) {
                    return false;
                }
                self.last_voice_state = Some(*command);
                true
            }
        }
    }
}

/// One explicit presence update. `status` is validated by the caller.
#[derive(Clone, Debug, PartialEq)]
pub struct PresenceCommand {
    pub status: String,
    pub activities: Vec<Value>,
    pub afk: bool,
}

/// Creates a one-slot, latest-command-wins presence input. No command is sent on creation.
pub fn presence_commands() -> (
    watch::Sender<Option<PresenceCommand>>,
    watch::Receiver<Option<PresenceCommand>>,
) {
    watch::channel(None)
}

async fn send_presence(sender: &GatewaySender, command: &PresenceCommand) -> Result<(), Error> {
    timeout(
        Duration::from_secs(5),
        send(
            sender,
            json!({"op":3,"d":{
                "status":command.status,
                "since":0,
                "activities":command.activities,
                "afk":command.afk
            }}),
        ),
    )
    .await
    .map_err(|_| Error::Reconnect)?
}

/// One explicit opcode-8 guild member request. `limit == 0` means all members.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct MemberRequest {
    pub guild_id: NonZeroU64,
    pub query: String,
    pub limit: u32,
    pub nonce: String,
}

/// Creates a one-slot, latest-request-wins member input.
pub fn member_requests() -> (
    watch::Sender<Option<MemberRequest>>,
    watch::Receiver<Option<MemberRequest>>,
) {
    watch::channel(None)
}

async fn send_member_request(sender: &GatewaySender, request: &MemberRequest) -> Result<(), Error> {
    timeout(
        Duration::from_secs(5),
        send(
            sender,
            json!({"op":8,"d":{
                "guild_id":request.guild_id.to_string(),
                "query":request.query,
                "limit":request.limit,
                // Left out, Discord sends the members without saying who is online.
                "presences":true,
                "nonce":request.nonce
            }}),
        ),
    )
    .await
    .map_err(|_| Error::Reconnect)?
}

/// One owner runs a session until cancellation or a terminal authentication/configuration error.
/// Tokens and full payloads are deliberately never logged.
pub async fn run(
    connector: Arc<dyn WsConnector>,
    token: String,
    properties: Value,
    output: mpsc::Sender<Event>,
    stop: watch::Receiver<bool>,
    selection: watch::Receiver<Option<(u64, u64)>>,
) -> Result<(), Error> {
    let (_wake, wake) = watch::channel(0u64);
    run_with_liveness(connector, token, properties, output, stop, selection, wake).await
}

/// Lifecycle requests are coalesced; the socket's existing single writer owns all frames.
#[allow(clippy::too_many_arguments)]
pub async fn run_with_liveness(
    connector: Arc<dyn WsConnector>,
    token: String,
    properties: Value,
    output: mpsc::Sender<Event>,
    stop: watch::Receiver<bool>,
    selection: watch::Receiver<Option<(u64, u64)>>,
    wake: watch::Receiver<u64>,
) -> Result<(), Error> {
    let (_commands, commands) = voice_commands();
    run_with_voice_commands(
        connector, token, properties, output, stop, selection, wake, commands,
    )
    .await
}

/// Runs the gateway with an explicit, coalescing voice command input.
#[allow(clippy::too_many_arguments)]
pub async fn run_with_voice_commands(
    connector: Arc<dyn WsConnector>,
    token: String,
    properties: Value,
    output: mpsc::Sender<Event>,
    stop: watch::Receiver<bool>,
    selection: watch::Receiver<Option<(u64, u64)>>,
    wake: watch::Receiver<u64>,
    commands: watch::Receiver<Option<VoiceCommand>>,
) -> Result<(), Error> {
    let (_presence, presence) = presence_commands();
    let (_members, members) = member_requests();
    let (_thread, thread) = thread_roster_requests();
    let (_window, window) = member_window_requests();
    run_with_command_input(
        connector,
        token,
        properties,
        output,
        stop,
        selection,
        wake,
        VoiceInput::Latest(commands),
        presence,
        members,
        thread,
        window,
    )
    .await
}

/// Runs the gateway with bounded, ordered voice command batches. Batches are consumed once.
#[allow(clippy::too_many_arguments)]
pub async fn run_with_voice_queue(
    connector: Arc<dyn WsConnector>,
    token: String,
    properties: Value,
    output: mpsc::Sender<Event>,
    stop: watch::Receiver<bool>,
    selection: watch::Receiver<Option<(u64, u64)>>,
    wake: watch::Receiver<u64>,
    commands: mpsc::Receiver<Vec<VoiceCommand>>,
) -> Result<(), Error> {
    let (_presence, presence) = presence_commands();
    run_with_voice_queue_and_presence(
        connector, token, properties, output, stop, selection, wake, commands, presence,
    )
    .await
}

/// Runs the gateway with bounded voice batches and a coalescing presence input.
#[allow(clippy::too_many_arguments)]
pub async fn run_with_voice_queue_and_presence(
    connector: Arc<dyn WsConnector>,
    token: String,
    properties: Value,
    output: mpsc::Sender<Event>,
    stop: watch::Receiver<bool>,
    selection: watch::Receiver<Option<(u64, u64)>>,
    wake: watch::Receiver<u64>,
    commands: mpsc::Receiver<Vec<VoiceCommand>>,
    presence: watch::Receiver<Option<PresenceCommand>>,
) -> Result<(), Error> {
    let (_members, members) = member_requests();
    run_with_voice_queue_presence_and_members(
        connector, token, properties, output, stop, selection, wake, commands, presence, members,
    )
    .await
}

/// Runs the gateway with voice, presence and a coalescing opcode-8 member request.
#[allow(clippy::too_many_arguments)]
pub async fn run_with_voice_queue_presence_and_members(
    connector: Arc<dyn WsConnector>,
    token: String,
    properties: Value,
    output: mpsc::Sender<Event>,
    stop: watch::Receiver<bool>,
    selection: watch::Receiver<Option<(u64, u64)>>,
    wake: watch::Receiver<u64>,
    commands: mpsc::Receiver<Vec<VoiceCommand>>,
    presence: watch::Receiver<Option<PresenceCommand>>,
    members: watch::Receiver<Option<MemberRequest>>,
) -> Result<(), Error> {
    let (_thread, thread) = thread_roster_requests();
    let (_window, window) = member_window_requests();
    run_with_thread_rosters(
        connector, token, properties, output, stop, selection, wake, commands, presence, members,
        thread, window,
    )
    .await
}

/// The thread whose participant list the account is looking at, if any. Opcode 37 carries it
/// as `thread_member_lists`, and Discord answers with `THREAD_MEMBER_LIST_UPDATE`.
pub fn thread_roster_requests() -> (watch::Sender<Option<u64>>, watch::Receiver<Option<u64>>) {
    watch::channel(None)
}

/// Member list rows are subscribed in chunks of this many, as the desktop client does (unofficial).
pub const MEMBER_CHUNK: u32 = 100;

/// How far down one channel's member list the account has scrolled, in chunks of
/// [`MEMBER_CHUNK`] rows. `attempt` changes to ask for the newest chunk again.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct MemberWindow {
    pub channel_id: u64,
    pub chunk: u32,
    pub attempt: u32,
}

pub fn member_window_requests() -> (
    watch::Sender<Option<MemberWindow>>,
    watch::Receiver<Option<MemberWindow>>,
) {
    watch::channel(None)
}

/// The first chunk plus the two newest ones: the service accepts only a few ranges at once.
fn member_ranges(chunk: u32) -> Vec<[u32; 2]> {
    let mut chunks = vec![0, chunk.saturating_sub(1), chunk];
    chunks.dedup();
    chunks
        .into_iter()
        .map(|c| {
            let first = c.saturating_mul(MEMBER_CHUNK);
            [first, first.saturating_add(MEMBER_CHUNK - 1)]
        })
        .collect()
}

/// Runs the gateway with voice, presence, member requests and a thread participant request.
#[allow(clippy::too_many_arguments)]
pub async fn run_with_thread_rosters(
    connector: Arc<dyn WsConnector>,
    token: String,
    properties: Value,
    output: mpsc::Sender<Event>,
    stop: watch::Receiver<bool>,
    selection: watch::Receiver<Option<(u64, u64)>>,
    wake: watch::Receiver<u64>,
    commands: mpsc::Receiver<Vec<VoiceCommand>>,
    presence: watch::Receiver<Option<PresenceCommand>>,
    members: watch::Receiver<Option<MemberRequest>>,
    thread: watch::Receiver<Option<u64>>,
    window: watch::Receiver<Option<MemberWindow>>,
) -> Result<(), Error> {
    run_with_command_input(
        connector,
        token,
        properties,
        output,
        stop,
        selection,
        wake,
        VoiceInput::Queue(commands),
        presence,
        members,
        thread,
        window,
    )
    .await
}

enum VoiceInput {
    Latest(watch::Receiver<Option<VoiceCommand>>),
    Queue(mpsc::Receiver<Vec<VoiceCommand>>),
}
impl VoiceInput {
    async fn next(&mut self) -> Option<Vec<VoiceCommand>> {
        match self {
            Self::Latest(receiver) => {
                receiver.changed().await.ok()?;
                Some(receiver.borrow_and_update().iter().copied().collect())
            }
            Self::Queue(receiver) => receiver.recv().await,
        }
    }
    fn discard(&mut self) {
        match self {
            Self::Latest(receiver) => {
                receiver.borrow_and_update();
            }
            Self::Queue(receiver) => while receiver.try_recv().is_ok() {},
        }
    }
    fn drain_ready(&mut self) -> Vec<VoiceCommand> {
        let mut pending = Vec::new();
        match self {
            Self::Latest(receiver) => {
                if receiver.has_changed().unwrap_or(false)
                    && let Some(command) = *receiver.borrow_and_update()
                {
                    pending.push(command);
                }
            }
            Self::Queue(receiver) => {
                while let Ok(batch) = receiver.try_recv() {
                    pending.extend(batch);
                }
            }
        }
        pending
    }
}
/// Whether a run of consecutive invalid-session replies has spent the local budget.
fn invalid_session_exhausted(consecutive: u32) -> bool {
    consecutive >= MAX_INVALID_SESSIONS
}

#[allow(clippy::too_many_arguments)]
async fn run_with_command_input(
    connector: Arc<dyn WsConnector>,
    token: String,
    properties: Value,
    output: mpsc::Sender<Event>,
    mut stop: watch::Receiver<bool>,
    selection: watch::Receiver<Option<(u64, u64)>>,
    wake: watch::Receiver<u64>,
    mut commands: VoiceInput,
    mut presence: watch::Receiver<Option<PresenceCommand>>,
    mut members: watch::Receiver<Option<MemberRequest>>,
    thread: watch::Receiver<Option<u64>>,
    window: watch::Receiver<Option<MemberWindow>>,
) -> Result<(), Error> {
    let mut resume = Resume::default();
    let mut own_user_id: Option<u64> = None;
    let mut failures = 0u32;
    let mut invalid_sessions = 0u32;
    let mut protocol_failures = 0u32;
    let mut subscription = Subscription {
        selection,
        sent: None,
        thread,
        sent_thread: None,
        window,
        sent_window: None,
        asked: Default::default(),
        wake,
        probe: watch::channel(None).0,
    };
    loop {
        let resuming = resume.id.is_some();
        emit(&output, Event::Connecting { resuming }, &mut stop).await?;
        if resuming {
            // Connecting to a stale resume URL can fail before HELLO.
            resume.attempts_without_ready += 1;
        }
        let mut connection_stop = stop.clone();
        subscription.probe.send_replace(None);
        let mut probe = subscription.probe.subscribe();
        let result = {
            let conn_fut = connection(
                &*connector,
                &token,
                &properties,
                &mut resume,
                &mut own_user_id,
                &output,
                &mut connection_stop,
                &mut subscription,
                &mut commands,
                &mut presence,
                &mut members,
            );
            tokio::pin!(conn_fut);
            tokio::select! {
                biased;
                _ = cancelled(&mut stop) => {
                    // Give the connection a brief bounded chance to flush any queued
                    // voice leave / stream stop commands before dropping the socket.
                    let _ = timeout(Duration::from_secs(1), &mut conn_fut).await;
                    return Ok(());
                }
                _ = probe_expired(&mut probe) => Err(Error::Reconnect),
                result = &mut conn_fut => result,
            }
        };
        match result {
            Err(Error::RateLimited) => return Err(Error::RateLimited),
            Err(Error::AuthInvalid) => return Err(Error::AuthInvalid),
            Err(Error::Configuration(code)) => return Err(Error::Configuration(code)),
            Err(Error::Cancelled) => return Ok(()),
            _ => {}
        }
        if matches!(result, Err(Error::SessionExpired))
            || resume.attempts_without_ready >= MAX_RESUME_ATTEMPTS
        {
            // Keep the invalid-session count: dropping resume state is how a fresh
            // session starts, and an opcode-9 streak must survive that reset.
            let ready_since = resume.ready_since;
            resume = Resume::default();
            resume.ready_since = ready_since;
        }
        // Only a connection that stayed projection-ready for a full minute proves the
        // streak over; merely opening a socket must not reset the fuse.
        let was_stable = resume
            .ready_since
            .is_some_and(|since| since.elapsed() >= STABLE_READY);
        resume.ready_since = None;
        if was_stable {
            invalid_sessions = 0;
            protocol_failures = 0;
        }
        commands.discard();
        emit(&output, Event::Disconnected, &mut stop).await?;
        if matches!(result, Err(Error::InvalidSession)) {
            invalid_sessions = invalid_sessions.saturating_add(1);
            emit(&output, Event::SessionInvalid, &mut stop).await?;
            if invalid_session_exhausted(invalid_sessions) {
                return Err(Error::InvalidSession);
            }
        }
        if matches!(result, Err(Error::Protocol)) {
            // Resuming cannot repair an undecodable baseline. Request fresh state
            // without treating the projection failure as revoked credentials.
            resume = Resume::default();
            protocol_failures += 1;
            if protocol_failures >= 3 {
                return Err(Error::Protocol);
            }
        }
        // Only a stable connection resets backoff; repeated failures must not spin.
        if was_stable {
            failures = 0;
        }
        let delay = if matches!(result, Err(Error::InvalidSession)) {
            Duration::from_millis(rand::random_range(1000..=5000))
        } else {
            Duration::from_millis((1000u64 << failures.min(5)) + rand::random_range(0..=1000))
        };
        failures = failures.saturating_add(1);
        tokio::select! {
            _ = cancelled(&mut stop) => return Ok(()),
            _ = tokio::time::sleep(delay) => {}
        }
        commands.discard();
    }
}

const MAX_ASKED_CHANNELS: usize = 1024;

#[derive(Default)]
struct AskedChannels {
    set: std::collections::HashSet<(u64, u64)>,
    order: std::collections::VecDeque<(u64, u64)>,
}

impl AskedChannels {
    fn insert(&mut self, key: (u64, u64)) -> bool {
        if !self.set.insert(key) {
            return false;
        }
        while self.order.len() >= MAX_ASKED_CHANNELS {
            if let Some(oldest) = self.order.pop_front() {
                self.set.remove(&oldest);
            }
        }
        self.order.push_back(key);
        true
    }

    fn clear(&mut self) {
        self.set.clear();
        self.order.clear();
    }
}

struct Subscription {
    selection: watch::Receiver<Option<(u64, u64)>>,
    sent: Option<(u64, u64)>,
    /// The thread whose participant list the account wants, and the one last requested.
    thread: watch::Receiver<Option<u64>>,
    sent_thread: Option<u64>,
    window: watch::Receiver<Option<MemberWindow>>,
    sent_window: Option<MemberWindow>,
    /// Channels whose member rows this client has asked for. Discord remembers them, even
    /// after the account moves to another server; cleared on fresh `READY` and bounded.
    asked: AskedChannels,
    wake: watch::Receiver<u64>,
    probe: watch::Sender<Option<tokio::time::Instant>>,
}

// Supervise outside connection(): bounded dispatch backpressure or a blocked send
// must not suspend the lifecycle deadline. Dropping this future cancels its timer.
async fn probe_expired(probe: &mut watch::Receiver<Option<tokio::time::Instant>>) {
    loop {
        let deadline = *probe.borrow_and_update();
        tokio::select! {
            biased;
            changed = probe.changed() => { if changed.is_err() { std::future::pending::<()>().await; } },
            _ = async { tokio::time::sleep_until(deadline.unwrap()).await }, if deadline.is_some() => return,
        }
    }
}

#[allow(clippy::too_many_arguments)]
async fn connection(
    connector: &dyn WsConnector,
    token: &str,
    properties: &Value,
    resume: &mut Resume,
    own_user_id: &mut Option<u64>,
    output: &mpsc::Sender<Event>,
    stop: &mut watch::Receiver<bool>,
    subscription: &mut Subscription,
    commands: &mut VoiceInput,
    presence: &mut watch::Receiver<Option<PresenceCommand>>,
    members: &mut watch::Receiver<Option<MemberRequest>>,
) -> Result<(), Error> {
    // The upgrade carries the same desktop identity as REST and the remote-auth socket:
    // user agent, page origin, language, no cache.
    let ws_headers: Vec<HttpHeader> = pc_identity::websocket_headers()
        .into_iter()
        .map(|(name, value)| HttpHeader {
            name: name.to_owned(),
            value,
        })
        .collect();
    let conn = tokio::select! {
        biased;
        _ = cancelled(stop) => return Err(Error::Cancelled),
        result = timeout(
            Duration::from_secs(30),
            connector.connect(
                resume.url.as_deref().unwrap_or(GATEWAY),
                &ws_headers,
                MAX_PAYLOAD as u32,
            ),
        ) => result.map_err(|_| TransportError::Timeout)??,
    };
    let mut inbound = Inbound::new(GatewaySocket::spawn(
        conn,
        &tokio::runtime::Handle::current(),
    ))?;
    let hello = tokio::select! {
        biased;
        _ = cancelled(stop) => return Err(Error::Cancelled),
        result = timeout(Duration::from_secs(30), inbound.next()) => {
            result.map_err(|_| TransportError::Timeout)??
        }
    };
    let interval = hello
        .d
        .get("heartbeat_interval")
        .and_then(Value::as_u64)
        .filter(|n| (100..=300_000).contains(n))
        .ok_or(Error::Protocol)?;
    if hello.op != 10 {
        return Err(Error::Protocol);
    }
    let state = Arc::new(Mutex::new(HeartbeatState {
        seq: resume.seq,
        awaiting_ack: false,
        ..HeartbeatState::default()
    }));
    let sender = inbound.socket.sender();
    let heartbeat_state = state.clone();
    let mut heartbeat = AbortOnDrop(tokio::runtime::Handle::current().spawn(async move {
        heartbeat(sender, heartbeat_state, Duration::from_millis(interval)).await
    }));
    let (identify, fresh) = match (&resume.id, resume.seq) {
        (Some(id), Some(seq)) => (
            json!({"op":6,"d":{"token":token,"session_id":id,"seq":seq}}),
            false,
        ),
        _ => (
            json!({"op":2,"d":{"token":token,"capabilities":IDENTIFY_CAPABILITIES,"properties":properties,"compress":false}}),
            true,
        ),
    };
    send(&inbound.socket.sender(), identify).await?;
    if fresh {
        CONNECTS.fetch_add(1, Ordering::Relaxed);
    }
    subscription.wake.borrow_and_update();
    let mut handshake_deadline = tokio::time::Instant::now() + HANDSHAKE_IDLE;
    let mut probe_deadline = None;
    let mut ready = false;
    let mut voice_pacer = VoicePacer::default();
    let mut projection: Option<tokio::sync::oneshot::Receiver<Result<(), ()>>> = None;
    let mut commands_open = true;
    loop {
        let payload = tokio::select! {
            biased;
            _ = cancelled(stop) => {
                if ready {
                    // Flush already-queued voice leave / stream stop commands before
                    // closing the socket so quitting drops the user from the call.
                    let pending = commands.drain_ready();
                    if !pending.is_empty() {
                        let _ = timeout(Duration::from_secs(1), async {
                            for command in pending {
                                let is_leave =
                                    command.stream.is_none() && command.channel_id.is_none();
                                let is_stop =
                                    matches!(command.stream, Some(StreamCommand::Stop(_)));
                                if (is_leave || is_stop)
                                    && voice_pacer.allows(&command, tokio::time::Instant::now())
                                {
                                    let _ =
                                        send_voice_command(&inbound.socket.sender(), command).await;
                                }
                            }
                        })
                        .await;
                    }
                }
                return Err(Error::Cancelled);
            }
            _ = tokio::time::sleep_until(handshake_deadline), if !ready && projection.is_none() => return Err(Error::Reconnect),
            _ = async { tokio::time::sleep_until(probe_deadline.unwrap()).await }, if probe_deadline.is_some() => return Err(Error::Reconnect),
            changed = subscription.wake.changed() => {
                if changed.is_err() { return Err(Error::Cancelled); }
                subscription.wake.borrow_and_update();
                if probe_deadline.is_none() {
                    // Bound queueing as well as ACK wait, without disturbing periodic ACK state.
                    probe_deadline = Some(tokio::time::Instant::now() + Duration::from_secs(5));
                    subscription.probe.send_replace(probe_deadline);
                    timeout(Duration::from_secs(5), requested_heartbeat(&inbound.socket.sender(), &state)).await.map_err(|_| Error::Reconnect)??;
                }
                continue;
            },
            result = &mut heartbeat.0 => return result.map_err(|_| Error::Cancelled)?,
            result = async { projection.as_mut().unwrap().await }, if projection.is_some() => {
                let outcome = result.map_err(|_| Error::Cancelled)?;
                projection = None;
                // A projection that could not decode this READY/RESUMED must not open
                // ready-gated sends. A fresh READY is needed, but credentials remain valid.
                if outcome.is_err() {
                    return Err(Error::Protocol);
                }
                resume.attempts_without_ready = 0;
                resume.ready_since = Some(tokio::time::Instant::now());
                ready = true;
                let desired = *subscription.selection.borrow_and_update();
                let thread = *subscription.thread.borrow_and_update();
                let window = *subscription.window.borrow_and_update();
                update_selection(&inbound.socket.sender(), subscription, desired, thread, window, true).await?;
                let command = presence.borrow_and_update().clone();
                if let Some(command) = command {
                    send_presence(&inbound.socket.sender(), &command).await?;
                }
                let request = members.borrow_and_update().clone();
                if let Some(request) = request {
                    send_member_request(&inbound.socket.sender(), &request).await?;
                }
                continue;
            },
            batch = commands.next(), if ready && commands_open => {
                if let Some(batch) = batch {
                    for command in batch {
                        let publishing = matches!(command.stream, Some(StreamCommand::Start(_)));
                        if voice_pacer.allows(&command, tokio::time::Instant::now()) {
                            let sent = send_voice_command(&inbound.socket.sender(), command).await;
                            if publishing {
                                // GatewaySender waits for the socket writer's acknowledgement.
                                // Diagnostics must never delay signalling behind the consumer.
                                let result = if sent.is_ok() { StreamStart::Written } else { StreamStart::WriteFailed };
                                let _ = output.try_send(Event::StreamStart(result));
                            }
                            sent?;
                            match command.stream {
                                Some(StreamCommand::Start(_)) => {
                                    STREAM_STARTS.fetch_add(1, Ordering::Relaxed);
                                }
                                Some(StreamCommand::Stop(_)) => {
                                    STREAM_STOPS.fetch_add(1, Ordering::Relaxed);
                                }
                                Some(StreamCommand::Watch(_)) => {}
                                None => {
                                    VOICE_STATE_UPDATES.fetch_add(1, Ordering::Relaxed);
                                }
                            }
                        } else if publishing {
                            let _ = output.try_send(Event::StreamStart(StreamStart::Filtered));
                        }
                    }
                } else { commands_open = false; }
                continue;
            },
            changed = presence.changed(), if ready => {
                if changed.is_err() { return Err(Error::Cancelled); }
                let command = presence.borrow_and_update().clone();
                if let Some(command) = command {
                    send_presence(&inbound.socket.sender(), &command).await?;
                }
                continue;
            },
            changed = members.changed(), if ready => {
                if changed.is_err() { return Err(Error::Cancelled); }
                let request = members.borrow_and_update().clone();
                if let Some(request) = request {
                    send_member_request(&inbound.socket.sender(), &request).await?;
                }
                continue;
            },
            changed = subscription.selection.changed(), if ready => {
                if changed.is_err() { return Err(Error::Cancelled); }
                let desired = *subscription.selection.borrow_and_update();
                let thread = *subscription.thread.borrow_and_update();
                let window = *subscription.window.borrow_and_update();
                update_selection(&inbound.socket.sender(), subscription, desired, thread, window, false).await?;
                continue;
            },
            changed = subscription.thread.changed(), if ready => {
                if changed.is_err() { return Err(Error::Cancelled); }
                let desired = *subscription.selection.borrow_and_update();
                let thread = *subscription.thread.borrow_and_update();
                let window = *subscription.window.borrow_and_update();
                update_selection(&inbound.socket.sender(), subscription, desired, thread, window, false).await?;
                continue;
            },
            changed = subscription.window.changed(), if ready => {
                if changed.is_err() { return Err(Error::Cancelled); }
                let desired = *subscription.selection.borrow_and_update();
                let thread = *subscription.thread.borrow_and_update();
                let window = *subscription.window.borrow_and_update();
                update_selection(&inbound.socket.sender(), subscription, desired, thread, window, false).await?;
                continue;
            },
            result = inbound.next() => result?,
        };
        match payload.op {
            0 => {
                let seq = payload.s.ok_or(Error::Protocol)?;
                // Only replay progress buys more time. Heartbeat ACKs prove socket
                // liveness but cannot tell us whether the session will resume.
                if !fresh && !ready && resume.seq < Some(seq) {
                    handshake_deadline = tokio::time::Instant::now() + HANDSHAKE_IDLE;
                }
                resume.seq = Some(seq);
                state.lock_recover().seq = Some(seq);
                if payload.t.as_deref() == Some("VOICE_STATE_UPDATE")
                    && own_user_id.is_some_and(|own| {
                        payload
                            .d
                            .get("user_id")
                            .and_then(Value::as_str)
                            .is_some_and(|id| id.parse::<u64>() == Ok(own))
                    })
                {
                    let channel_id = payload
                        .d
                        .get("channel_id")
                        .and_then(Value::as_str)
                        .and_then(|id| id.parse::<u64>().ok());
                    let session_changed = payload
                        .d
                        .get("session_id")
                        .and_then(Value::as_str)
                        .filter(|value| !value.is_empty())
                        .zip(resume.id.as_deref())
                        .is_some_and(|(event_session, own_session)| event_session != own_session);
                    // The server disconnected us, moved us, or another device took
                    // over the call: the next join is fresh, not a repeat.
                    voice_pacer.own_voice_state_changed(channel_id, session_changed);
                }
                if payload.t.as_deref() == Some("CALL_DELETE")
                    && let Some(channel_id) = payload
                        .d
                        .get("channel_id")
                        .and_then(Value::as_str)
                        .and_then(|id| id.parse::<u64>().ok())
                {
                    voice_pacer.call_deleted(channel_id);
                }
                if payload.t.as_deref() == Some("READY") {
                    subscription.asked.clear();
                    subscription.sent = None;
                    subscription.sent_thread = None;
                    subscription.sent_window = None;
                    *own_user_id = payload
                        .d
                        .get("user")
                        .and_then(|user| user.get("id"))
                        .and_then(Value::as_str)
                        .and_then(|id| id.parse::<u64>().ok());
                    resume.url = payload
                        .d
                        .get("resume_gateway_url")
                        .and_then(Value::as_str)
                        .map(resume_url)
                        .transpose()?;
                    resume.id = Some(
                        payload
                            .d
                            .get("session_id")
                            .and_then(Value::as_str)
                            .ok_or(Error::Protocol)?
                            .to_owned(),
                    );
                }
                if payload.t.as_deref() == Some("STREAM_DELETE")
                    && let Some(key) = payload.d.get("stream_key").and_then(Value::as_str)
                {
                    // The server ended this stream key; forget it before the
                    // event travels on, so the next start of the same key is
                    // not filtered as a repeat of the dead stream.
                    voice_pacer.stream_deleted(key);
                }
                let became_ready = matches!(payload.t.as_deref(), Some("READY" | "RESUMED"));
                if became_ready {
                    // `Ready` only announces that READY/RESUMED arrived; consumers must
                    // not treat it as usable state. That opens on the projection ack.
                    emit(output, Event::Ready, stop).await?;
                }
                emit(output, Event::Dispatch(payload), stop).await?;
                if became_ready {
                    let (ack, wait) = tokio::sync::oneshot::channel();
                    emit(output, Event::ProjectionReady(ack), stop).await?;
                    // FIFO output keeps later dispatches behind READY's projection.
                    // Keep reading control frames while the consumer applies READY;
                    // the existing bounded output queue still provides backpressure.
                    ready = false;
                    projection = Some(wait);
                    // The desktop client announces its heartbeat session and first beat
                    // right after READY, not a full interval later.
                    send_heartbeats(&inbound.socket.sender(), &state).await?;
                }
            }
            1 => {
                // A requested beat must not start the periodic ACK deadline.
                requested_heartbeat(&inbound.socket.sender(), &state).await?;
            }
            7 => return Err(Error::Reconnect),
            9 => {
                if payload.d != Value::Bool(true) {
                    *resume = Resume {
                        ready_since: resume.ready_since,
                        ..Default::default()
                    };
                }
                return Err(Error::InvalidSession);
            }
            11 => {
                state.lock_recover().awaiting_ack = false;
                probe_deadline = None;
                subscription.probe.send_replace(None);
            }
            _ => {}
        }
    }
}

async fn update_selection(
    sender: &GatewaySender,
    subscription: &mut Subscription,
    desired: Option<(u64, u64)>,
    thread: Option<u64>,
    window: Option<MemberWindow>,
    replay: bool,
) -> Result<(), Error> {
    let Subscription {
        sent,
        sent_thread,
        sent_window,
        asked,
        ..
    } = subscription;
    // A participant list only means something inside a guild the account is looking at.
    let thread = desired.and(thread);
    // A window left over from another channel does not apply to this one.
    let window = window.filter(|w| desired.is_some_and(|(_, channel)| channel == w.channel_id));
    if !replay && *sent == desired && *sent_thread == thread && *sent_window == window {
        return Ok(());
    }
    // Asking again for rows Discord already holds changes nothing for it, so it never sends
    // the list again and a return visit stays empty. A different window first makes the real
    // one new. An empty range list is not an option: Discord closes with code 4002.
    // A replay is the same session's own selection again, which already has its rows.
    if let Some((guild, channel)) = desired
        && *sent != desired
        && !asked.insert((guild, channel))
    {
        let other = json!({"channels":{channel.to_string(): [[100,199]]}});
        let mut preflight = serde_json::Map::new();
        preflight.insert(guild.to_string(), other);
        send(sender, json!({"op":37,"d":{"subscriptions":preflight}})).await?;
    }
    let chunk = window.map_or(0, |w| w.chunk);
    // A retry of the same chunk: the service only sends rows it does not already hold, so
    // drop the newest range first and ask for it again.
    if let Some((guild, channel)) = desired
        && *sent == desired
        && chunk > 0
        && sent_window.is_some_and(|old| {
            old.chunk == chunk && window.is_some_and(|new| new.attempt != old.attempt)
        })
    {
        let mut without = serde_json::Map::new();
        without.insert(
            guild.to_string(),
            json!({"channels":{channel.to_string(): member_ranges(chunk - 1)}}),
        );
        send(sender, json!({"op":37,"d":{"subscriptions":without}})).await?;
    }
    let mut subscriptions = serde_json::Map::new();
    if let Some((guild, _)) = *sent
        && desired.is_none_or(|(new_guild, _)| new_guild != guild)
    {
        subscriptions.insert(guild.to_string(), json!({"channels":{}}));
    }
    if let Some((guild, channel)) = desired {
        let mut subscription = json!({"typing":true,"activities":true,"threads":true,"channels":{channel.to_string(): member_ranges(chunk)}});
        match thread {
            Some(thread) => {
                subscription["thread_member_lists"] = json!([thread.to_string()]);
            }
            // Closing the list tells Discord to stop sending it.
            None if sent_thread.is_some() => {
                subscription["thread_member_lists"] = json!([]);
            }
            None => {}
        }
        subscriptions.insert(guild.to_string(), subscription);
    }
    if !subscriptions.is_empty() {
        send(sender, json!({"op":37,"d":{"subscriptions":subscriptions}})).await?;
    }
    *sent = desired;
    *sent_thread = thread;
    *sent_window = window;
    Ok(())
}

fn resume_url(value: &str) -> Result<String, Error> {
    let mut url = url::Url::parse(value).map_err(|_| Error::Protocol)?;
    let host = url.host_str().ok_or(Error::Protocol)?;
    if url.scheme() != "wss"
        || !(host == "discord.gg" || host.ends_with(".discord.gg"))
        || !url.username().is_empty()
        || url.password().is_some()
        || url.port().is_some()
    {
        return Err(Error::Protocol);
    }
    url.set_query(Some("v=9&encoding=json&compress=zstd-stream"));
    Ok(url.to_string())
}

struct AbortOnDrop<T>(tokio::task::JoinHandle<T>);
impl<T> Drop for AbortOnDrop<T> {
    fn drop(&mut self) {
        self.0.abort();
    }
}

/// QoS reason bits, as the desktop client reports them in opcode 40 (unofficial,
/// recorded 2026-11-20): a heartbeat reports every reason seen since the previous one.
const QOS_FOREGROUNDED: u8 = 1;
const QOS_RTC_CONNECTED: u8 = 2;

fn qos_reasons(state: &mut HeartbeatState) -> u8 {
    let (focused, rtc_connected) = pc_identity::activity();
    let reasons =
        u8::from(focused) * QOS_FOREGROUNDED + u8::from(rtc_connected) * QOS_RTC_CONNECTED;
    state.reported |= reasons;
    state.next = Some(reasons);
    reasons
}

fn qos_heartbeat(state: &mut HeartbeatState) -> Value {
    let reported = state.reported;
    if let Some(next) = state.next.take() {
        state.reported = next;
    }
    let mut reasons = Vec::new();
    if reported & QOS_FOREGROUNDED != 0 {
        reasons.push("foregrounded");
    }
    if reported & QOS_RTC_CONNECTED != 0 {
        reasons.push("rtc_connected");
    }
    json!({"op":40,"d":{"seq":state.seq,"qos":{"active":reported != 0,"ver":31,"reasons":reasons}}})
}

/// The opcode 41 announcement of the current heartbeat session, unless this connection
/// already announced it or there is none.
fn qos_session(state: &mut HeartbeatState) -> Option<Value> {
    let (session, started_ms) = pc_identity::heartbeat_session()?;
    if state.announced.as_deref() == Some(session.as_str()) {
        return None;
    }
    let packet = json!({"op":41,"d":{
        "initialization_timestamp":started_ms,
        "session_id":session,
        "client_launch_id":pc_identity::launch_id(),
    }});
    state.announced = Some(session);
    Some(packet)
}

/// Sends the desktop heartbeat pair: opcode 41 when a session is current and unannounced
/// on this connection, then opcode 40 with the QoS reasons observed since the last beat.
/// The service acknowledges each beat with opcode 11, exactly as it did the bare beat.
async fn send_heartbeats(
    sender: &GatewaySender,
    state: &Mutex<HeartbeatState>,
) -> Result<(), Error> {
    let (session, beat) = {
        let mut s = state.lock_recover();
        qos_reasons(&mut s);
        let session = qos_session(&mut s);
        let beat = qos_heartbeat(&mut s);
        (session, beat)
    };
    if let Some(packet) = session {
        send(sender, packet).await?;
    }
    send(sender, beat).await
}

async fn requested_heartbeat(
    sender: &GatewaySender,
    state: &Mutex<HeartbeatState>,
) -> Result<(), Error> {
    send_heartbeats(sender, state).await
}

async fn heartbeat(
    sender: GatewaySender,
    state: Arc<Mutex<HeartbeatState>>,
    interval: Duration,
) -> Result<(), Error> {
    let jitter = Duration::from_secs_f64(interval.as_secs_f64() * rand::random::<f64>());
    tokio::time::sleep(jitter).await;
    loop {
        {
            let mut s = state.lock_recover();
            if s.awaiting_ack {
                return Err(Error::Heartbeat);
            }
            s.awaiting_ack = true;
        }
        send_heartbeats(&sender, &state).await?;
        tokio::time::sleep(interval).await;
    }
}
async fn send(sender: &GatewaySender, value: Value) -> Result<(), Error> {
    timeout(
        Duration::from_secs(15),
        sender.send(WsFrame::Text(value.to_string())),
    )
    .await
    .map_err(|_| TransportError::Timeout)??;
    Ok(())
}
async fn cancelled(stop: &mut watch::Receiver<bool>) {
    loop {
        if *stop.borrow() {
            return;
        }
        if stop.changed().await.is_err() {
            return;
        }
    }
}
async fn emit(
    output: &mpsc::Sender<Event>,
    event: Event,
    stop: &mut watch::Receiver<bool>,
) -> Result<(), Error> {
    tokio::select! {
        biased;
        _ = cancelled(stop) => Err(Error::Cancelled),
        result = output.send(event) => result.map_err(|_| Error::Cancelled),
    }
}
struct Inbound {
    socket: GatewaySocket,
    decoder: Option<Decoder>,
    in_flight: Option<tokio::task::JoinHandle<(Decoder, Result<GatewayPayload, Error>)>>,
}
impl Inbound {
    fn new(socket: GatewaySocket) -> Result<Self, Error> {
        Ok(Self {
            socket,
            decoder: Decoder::new()?,
            in_flight: None,
        })
    }
    async fn next(&mut self) -> Result<GatewayPayload, Error> {
        if self.in_flight.is_none() {
            let frame = self.socket.recv().await.ok_or(Error::Reconnect)?;
            let frame = match frame {
                // A rate limit stops automatic retries without invalidating credentials.
                Err(TransportError::Closed { code: 4008, .. }) => return Err(Error::RateLimited),
                Err(TransportError::Closed {
                    code: 4007 | 4009, ..
                }) => return Err(Error::SessionExpired),
                Err(TransportError::Closed { code: 4004, .. }) => return Err(Error::AuthInvalid),
                Err(TransportError::Closed { code, .. })
                    if [4010, 4011, 4012, 4013, 4014].contains(&code) =>
                {
                    return Err(Error::Configuration(code));
                }
                other => other?,
            };

            let mut owned = self.decoder.take().ok_or(Error::Protocol)?;
            self.in_flight = Some(tokio::task::spawn_blocking(move || {
                let result = owned.decode(frame);
                (owned, result)
            }));
        }
        // The handle belongs to Inbound, not this future. Cancelling next() on a
        // selection change preserves both the consumed frame and the zstd stream.
        // Only one decode runs at a time; the bounded socket retains backpressure.
        let (decoder, result) = self
            .in_flight
            .as_mut()
            .unwrap()
            .await
            .map_err(|_| Error::Cancelled)?;
        self.in_flight = None;
        self.decoder = Some(decoder);
        result
    }
}
struct Decoder {
    zstd: zstd::stream::raw::Decoder<'static>,
    #[cfg(test)]
    gate: Option<(
        tokio::sync::oneshot::Sender<()>,
        std::sync::mpsc::Receiver<()>,
    )>,
}
impl Decoder {
    fn new() -> Result<Option<Self>, Error> {
        Ok(Some(Self {
            zstd: zstd::stream::raw::Decoder::new().map_err(|_| Error::Protocol)?,
            #[cfg(test)]
            gate: None,
        }))
    }
    fn decode(&mut self, frame: WsFrame) -> Result<GatewayPayload, Error> {
        #[cfg(test)]
        if let Some((entered, release)) = self.gate.take() {
            let _ = entered.send(());
            release.recv().unwrap();
        }
        use zstd::stream::raw::{InBuffer, Operation, OutBuffer};
        let bytes = match frame {
            WsFrame::Text(text) => text.into_bytes(),
            WsFrame::Binary(data) => {
                let mut input = InBuffer::around(&data);
                // Compressed READY frames inflate several times; reserve up front.
                let mut bytes = Vec::with_capacity(data.len().saturating_mul(4).min(MAX_PAYLOAD));
                loop {
                    let before = input.pos();
                    let mut chunk = [0; 65536];
                    let mut output = OutBuffer::around(&mut chunk);
                    self.zstd
                        .run(&mut input, &mut output)
                        .map_err(|_| Error::Protocol)?;
                    let n = output.pos();
                    if bytes.len() + n > MAX_PAYLOAD {
                        return Err(TransportError::TooLarge.into());
                    }
                    bytes.extend_from_slice(&chunk[..n]);
                    if input.pos() == data.len() && n < chunk.len() {
                        break;
                    }
                    if input.pos() == before && n == 0 {
                        return Err(Error::Protocol);
                    }
                }
                bytes
            }
        };
        if bytes.len() > MAX_PAYLOAD {
            return Err(TransportError::TooLarge.into());
        }
        serde_json::from_slice(&bytes).map_err(|_| Error::Protocol)
    }
}

/// Auth-free integration probe, using the same bounded socket and decoder as a session.
pub async fn probe(connector: &dyn WsConnector) -> Result<u64, Error> {
    timeout(Duration::from_secs(30), async {
        let conn = connector.connect(GATEWAY, &[], MAX_PAYLOAD as u32).await?;
        let mut inbound = Inbound::new(GatewaySocket::spawn(
            conn,
            &tokio::runtime::Handle::current(),
        ))?;
        let hello = inbound.next().await?;
        if hello.op != 10 {
            return Err(Error::Protocol);
        }
        hello
            .d
            .get("heartbeat_interval")
            .and_then(Value::as_u64)
            .filter(|n| *n > 0)
            .ok_or(Error::Protocol)
    })
    .await
    .map_err(|_| TransportError::Timeout)?
}

#[cfg(test)]
mod tests {
    use super::*;
    use pc_transport::{HttpHeader, WsConn};
    struct Fake {
        incoming: tokio::sync::Mutex<mpsc::Receiver<Result<WsFrame, TransportError>>>,
        outgoing: mpsc::Sender<Value>,
        closes: Mutex<Vec<u16>>,
    }
    #[async_trait::async_trait]
    impl WsConn for Fake {
        async fn receive(&self) -> Result<WsFrame, TransportError> {
            self.incoming
                .lock()
                .await
                .recv()
                .await
                .unwrap_or(Err(TransportError::Cancelled))
        }
        async fn send(&self, frame: WsFrame) -> Result<(), TransportError> {
            let WsFrame::Text(text) = frame else {
                panic!("expected JSON");
            };
            self.outgoing
                .send(serde_json::from_str(&text).unwrap())
                .await
                .map_err(|_| TransportError::Cancelled)
        }
        fn close(&self, code: u16, _: &str) {
            self.closes.lock_recover().push(code);
        }
    }
    struct Connector(Arc<Fake>);
    #[async_trait::async_trait]
    impl WsConnector for Connector {
        async fn connect(
            &self,
            _: &str,
            _: &[HttpHeader],
            max: u32,
        ) -> Result<Arc<dyn WsConn>, TransportError> {
            assert_eq!(max, MAX_PAYLOAD as u32);
            Ok(self.0.clone())
        }
    }
    type Input = mpsc::Sender<Result<WsFrame, TransportError>>;
    fn fake() -> (Arc<Fake>, Input, mpsc::Receiver<Value>) {
        let (tx, rx) = mpsc::channel(32);
        let (outgoing, outgoing_rx) = mpsc::channel(32);
        (
            Arc::new(Fake {
                incoming: tokio::sync::Mutex::new(rx),
                outgoing,
                closes: Mutex::new(vec![]),
            }),
            tx,
            outgoing_rx,
        )
    }
    async fn input(tx: &Input, value: Value) {
        tx.send(Ok(WsFrame::Text(value.to_string()))).await.unwrap();
    }
    fn voice(guild: u64, channel: Option<u64>, mute: bool, deaf: bool) -> VoiceCommand {
        VoiceCommand {
            guild_id: NonZeroU64::new(guild),
            channel_id: channel.map(|id| NonZeroU64::new(id).unwrap()),
            self_mute: mute,
            self_deaf: deaf,
            ..Default::default()
        }
    }
    fn direct(channel: u64, mute: bool, deaf: bool) -> VoiceCommand {
        VoiceCommand {
            guild_id: None,
            channel_id: NonZeroU64::new(channel),
            self_mute: mute,
            self_deaf: deaf,
            ..Default::default()
        }
    }

    #[tokio::test]
    async fn voice_command_serializes_an_absent_guild_as_null() {
        let (conn, _input, mut sent) = fake();
        let socket = GatewaySocket::spawn(conn.clone(), &tokio::runtime::Handle::current());
        send_voice_command(&socket.sender(), voice(1, Some(2), false, false))
            .await
            .unwrap();
        assert_eq!(
            sent.recv().await.unwrap(),
            json!({"op":4,"d":{"guild_id":"1","channel_id":"2","self_mute":false,"self_deaf":false,"self_video":false}})
        );
        send_voice_command(&socket.sender(), direct(2, true, false))
            .await
            .unwrap();
        assert_eq!(
            sent.recv().await.unwrap(),
            json!({"op":4,"d":{"guild_id":null,"channel_id":"2","self_mute":true,"self_deaf":false,"self_video":false}})
        );
        drop(socket);
    }

    #[tokio::test]
    async fn direct_message_join_sends_call_connect_before_voice_state_update() {
        let (conn, _input, mut sent) = fake();
        let socket = GatewaySocket::spawn(conn.clone(), &tokio::runtime::Handle::current());
        send_voice_command(
            &socket.sender(),
            VoiceCommand {
                call_connect: true,
                ..direct(42, false, false)
            },
        )
        .await
        .unwrap();
        assert_eq!(
            sent.recv().await.unwrap(),
            json!({"op":13,"d":{"channel_id":"42"}})
        );
        assert_eq!(
            sent.recv().await.unwrap(),
            json!({"op":4,"d":{"guild_id":null,"channel_id":"42","self_mute":false,"self_deaf":false,"self_video":false}})
        );
        // Guild joins never emit op 13 even if call_connect is set.
        send_voice_command(
            &socket.sender(),
            VoiceCommand {
                call_connect: true,
                ..voice(1, Some(2), false, false)
            },
        )
        .await
        .unwrap();
        assert_eq!(
            sent.recv().await.unwrap(),
            json!({"op":4,"d":{"guild_id":"1","channel_id":"2","self_mute":false,"self_deaf":false,"self_video":false}})
        );
        assert!(sent.try_recv().is_err());
        drop(socket);
    }

    #[tokio::test]
    async fn voice_command_carries_the_stream_flag_only_when_true() {
        let (conn, _input, mut sent) = fake();
        let socket = GatewaySocket::spawn(conn.clone(), &tokio::runtime::Handle::current());
        let sharing = VoiceCommand {
            self_stream: true,
            ..voice(1, Some(2), false, false)
        };
        send_voice_command(&socket.sender(), sharing).await.unwrap();
        assert_eq!(
            sent.recv().await.unwrap(),
            json!({"op":4,"d":{"guild_id":"1","channel_id":"2","self_mute":false,"self_deaf":false,"self_video":false,"self_stream":true}})
        );
        // A command that never mentions the screen omits self_stream and sends self_video: false.
        assert!(!VoiceCommand::default().self_stream);
        send_voice_command(&socket.sender(), voice(1, Some(2), false, false))
            .await
            .unwrap();
        assert_eq!(
            sent.recv().await.unwrap(),
            json!({"op":4,"d":{"guild_id":"1","channel_id":"2","self_mute":false,"self_deaf":false,"self_video":false}})
        );
        drop(socket);
    }

    #[tokio::test(start_paused = true)]
    async fn member_request_is_sent_after_ready_and_on_change() {
        let (conn, tx, mut sent) = fake();
        let (events, mut received) = mpsc::channel(32);
        let (stop, stop_rx) = watch::channel(false);
        let (_select, selection) = watch::channel(None);
        let (_wake, wake) = watch::channel(0);
        let (_commands, command_rx) = mpsc::channel(16);
        let (_presence, presence_rx) = presence_commands();
        let (members, members_rx) = member_requests();
        let task = tokio::spawn(run_with_voice_queue_presence_and_members(
            Arc::new(Connector(conn)),
            "fixture".into(),
            json!({}),
            events,
            stop_rx,
            selection,
            wake,
            command_rx,
            presence_rx,
            members_rx,
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
        while sent.recv().await.unwrap()["op"] != 2 {}
        members.send_replace(Some(MemberRequest {
            guild_id: NonZeroU64::new(5).unwrap(),
            query: String::new(),
            limit: 0,
            nonce: "5-1".into(),
        }));
        input(
            &tx,
            json!({"op":0,"t":"READY","s":1,"d":{"session_id":"session"}}),
        )
        .await;
        let ack = loop {
            if let Event::ProjectionReady(ack) = received.recv().await.unwrap() {
                break ack;
            }
        };
        ack.send(Ok(())).unwrap();
        let first = loop {
            let value = sent.recv().await.unwrap();
            if value["op"] == 8 {
                break value;
            }
        };
        assert_eq!(first["d"]["guild_id"], "5");
        assert_eq!(first["d"]["query"], "");
        assert_eq!(first["d"]["limit"], 0);
        assert_eq!(first["d"]["presences"], true);
        assert_eq!(first["d"]["nonce"], "5-1");
        members.send_replace(Some(MemberRequest {
            guild_id: NonZeroU64::new(5).unwrap(),
            query: "ana".into(),
            limit: 100,
            nonce: "5-2".into(),
        }));
        let second = loop {
            let value = sent.recv().await.unwrap();
            if value["op"] == 8 {
                break value;
            }
        };
        assert_eq!(second["d"]["query"], "ana");
        assert_eq!(second["d"]["limit"], 100);
        assert_eq!(second["d"]["nonce"], "5-2");
        stop.send(true).unwrap();
        task.await.unwrap().unwrap();
    }

    #[test]
    fn asked_channels_is_bounded_and_evicts_oldest() {
        let mut asked = AskedChannels::default();
        for i in 1..=(MAX_ASKED_CHANNELS as u64 + 5) {
            assert!(asked.insert((1, i)));
        }
        assert_eq!(asked.set.len(), MAX_ASKED_CHANNELS);
        assert_eq!(asked.order.len(), MAX_ASKED_CHANNELS);
        // Oldest entry (1, 1) was evicted so re-inserting succeeds.
        assert!(asked.insert((1, 1)));
        // Most recent entry is still present.
        assert!(!asked.insert((1, MAX_ASKED_CHANNELS as u64 + 5)));
        asked.clear();
        assert!(asked.set.is_empty());
        assert!(asked.order.is_empty());
    }

    #[tokio::test(start_paused = true)]
    async fn fresh_ready_clears_subscription_state_without_preflight_or_stale_unsubscribe() {
        let (conn, tx, mut sent) = fake();
        let (events, mut received) = mpsc::channel(32);
        let (stop, stop_rx) = watch::channel(false);
        let (select, selection) = watch::channel(Some((1, 2)));
        let (_wake, wake) = watch::channel(0);
        let (_commands, command_rx) = mpsc::channel(16);
        let task = tokio::spawn(run_with_voice_queue(
            Arc::new(Connector(conn)),
            "fixture".into(),
            json!({}),
            events,
            stop_rx,
            selection,
            wake,
            command_rx,
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
        while sent.recv().await.unwrap()["op"] != 2 {}
        input(
            &tx,
            json!({"op":0,"t":"READY","s":1,"d":{"session_id":"s1","user":{"id":"777"}}}),
        )
        .await;
        loop {
            if let Event::ProjectionReady(ack) = received.recv().await.unwrap() {
                ack.send(Ok(())).unwrap();
                break;
            }
        }
        // First session subscribes to (1, 2) then switches to (3, 4).
        let first = loop {
            let frame = sent.recv().await.unwrap();
            if frame["op"] == 37 {
                break frame;
            }
        };
        assert!(first["d"]["subscriptions"]["1"]["channels"]["2"].is_array());
        select.send(Some((3, 4))).unwrap();
        let second = loop {
            let frame = sent.recv().await.unwrap();
            if frame["op"] == 37 {
                break frame;
            }
        };
        assert!(second["d"]["subscriptions"]["3"]["channels"]["4"].is_array());

        // Move back to (1, 2) right as session is invalidated (op 9, d: false).
        input(&tx, json!({"op":9,"d":false})).await;
        while !matches!(received.recv().await, Some(Event::Disconnected)) {}
        select.send(Some((1, 2))).unwrap();
        while !matches!(
            received.recv().await,
            Some(Event::Connecting { resuming: false })
        ) {}
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
        while sent.recv().await.unwrap()["op"] != 2 {}
        input(
            &tx,
            json!({"op":0,"t":"READY","s":1,"d":{"session_id":"s2","user":{"id":"777"}}}),
        )
        .await;
        loop {
            if let Event::ProjectionReady(ack) = received.recv().await.unwrap() {
                ack.send(Ok(())).unwrap();
                break;
            }
        }
        // On fresh READY, the first op 37 must subscribe directly to (1,2) [[0,99]]
        // with NO preflight [[100,199]] and NO stale unsubscribe for guild 3.
        let fresh_sub = loop {
            let frame = sent.recv().await.unwrap();
            if frame["op"] == 37 {
                break frame;
            }
        };
        let subs = fresh_sub["d"]["subscriptions"].as_object().unwrap();
        assert!(
            !subs.contains_key("3"),
            "stale guild 3 unsubscribe sent: {subs:?}"
        );
        assert_eq!(subs["1"]["channels"]["2"], json!([[0, 99]]));

        stop.send(true).unwrap();
        task.await.unwrap().unwrap();
    }

    #[tokio::test(start_paused = true)]
    async fn presence_is_sent_after_ready_and_on_change() {
        let (conn, tx, mut sent) = fake();
        let (events, mut received) = mpsc::channel(32);
        let (stop, stop_rx) = watch::channel(false);
        let (_select, selection) = watch::channel(None);
        let (_wake, wake) = watch::channel(0);
        let (_commands, command_rx) = mpsc::channel(16);
        let (presence, presence_rx) = presence_commands();
        let task = tokio::spawn(run_with_voice_queue_and_presence(
            Arc::new(Connector(conn)),
            "fixture".into(),
            json!({}),
            events,
            stop_rx,
            selection,
            wake,
            command_rx,
            presence_rx,
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
        while sent.recv().await.unwrap()["op"] != 2 {}
        presence.send_replace(Some(PresenceCommand {
            status: "idle".into(),
            activities: vec![json!({"type":4,"state":"testing","name":"Custom Status"})],
            afk: false,
        }));
        input(
            &tx,
            json!({"op":0,"t":"READY","s":1,"d":{"session_id":"session"}}),
        )
        .await;
        let ack = loop {
            if let Event::ProjectionReady(ack) = received.recv().await.unwrap() {
                break ack;
            }
        };
        ack.send(Ok(())).unwrap();
        let first = loop {
            let value = sent.recv().await.unwrap();
            if value["op"] == 3 {
                break value;
            }
        };
        assert_eq!(first["d"]["status"], "idle");
        assert_eq!(first["d"]["activities"][0]["state"], "testing");
        presence.send_replace(Some(PresenceCommand {
            status: "dnd".into(),
            activities: vec![],
            afk: false,
        }));
        let second = loop {
            let value = sent.recv().await.unwrap();
            if value["op"] == 3 {
                break value;
            }
        };
        assert_eq!(second["d"]["status"], "dnd");
        assert_eq!(second["d"]["activities"], json!([]));
        stop.send(true).unwrap();
        task.await.unwrap().unwrap();
    }

    #[tokio::test(start_paused = true)]
    async fn queued_voice_commands_are_ordered_and_discarded_on_reconnect() {
        let before = gateway_activity();
        let (conn, tx, mut sent) = fake();
        let (events, mut received) = mpsc::channel(32);
        let (stop, stop_rx) = watch::channel(false);
        let (_select, selection) = watch::channel(None);
        let (_wake, wake) = watch::channel(0);
        let (commands, command_rx) = mpsc::channel(16);
        let task = tokio::spawn(run_with_voice_queue(
            Arc::new(Connector(conn)),
            "fixture".into(),
            json!({}),
            events,
            stop_rx,
            selection,
            wake,
            command_rx,
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
        while sent.recv().await.unwrap()["op"] != 2 {}
        let guild_stream = StreamTarget {
            guild: NonZeroU64::new(1),
            channel: NonZeroU64::new(2).unwrap(),
            owner: NonZeroU64::new(5).unwrap(),
        };
        let call_stream = StreamTarget {
            guild: None,
            channel: NonZeroU64::new(4).unwrap(),
            owner: NonZeroU64::new(6).unwrap(),
        };
        commands
            .try_send(vec![
                VoiceCommand {
                    self_video: Some(true),
                    ..voice(1, Some(2), false, false)
                },
                StreamCommand::Start(guild_stream).into(),
            ])
            .unwrap();
        commands
            .try_send(vec![
                StreamCommand::Watch(guild_stream).into(),
                StreamCommand::Stop(guild_stream).into(),
                VoiceCommand {
                    self_video: Some(false),
                    ..voice(1, None, false, false)
                },
                direct(4, false, false),
                StreamCommand::Start(call_stream).into(),
                StreamCommand::Watch(call_stream).into(),
            ])
            .unwrap();
        input(
            &tx,
            json!({"op":0,"t":"READY","s":1,"d":{"session_id":"session"}}),
        )
        .await;
        loop {
            if let Event::ProjectionReady(ack) = received.recv().await.unwrap() {
                ack.send(Ok(())).unwrap();
                break;
            }
        }
        // The READY beat precedes the queued voice commands.
        while sent.recv().await.unwrap()["op"] != 40 {}
        for expected in [
            json!({"op":4,"d":{"guild_id":"1","channel_id":"2","self_mute":false,"self_deaf":false,"self_video":true}}),
            json!({"op":18,"d":{"type":"guild","guild_id":"1","channel_id":"2","preferred_region":null}}),
            json!({"op":20,"d":{"stream_key":"guild:1:2:5"}}),
            json!({"op":19,"d":{"stream_key":"guild:1:2:5"}}),
            json!({"op":4,"d":{"guild_id":"1","channel_id":null,"self_mute":false,"self_deaf":false,"self_video":false}}),
            json!({"op":4,"d":{"guild_id":null,"channel_id":"4","self_mute":false,"self_deaf":false,"self_video":false}}),
            json!({"op":18,"d":{"type":"call","guild_id":null,"channel_id":"4","preferred_region":null}}),
            json!({"op":20,"d":{"stream_key":"call:4:6"}}),
        ] {
            let frame = sent.recv().await.unwrap();
            assert_eq!(frame, expected);
        }
        let after = gateway_activity();
        assert!(after.connects > before.connects);
        assert!(after.voice_state_updates >= before.voice_state_updates + 3);
        assert!(after.stream_starts >= before.stream_starts + 2);
        assert!(after.stream_stops > before.stream_stops);
        input(&tx, json!({"op":7})).await;
        while !matches!(received.recv().await, Some(Event::Disconnected)) {}
        commands
            .try_send(vec![
                StreamCommand::Stop(call_stream).into(),
                VoiceCommand {
                    self_video: Some(false),
                    ..VoiceCommand::default()
                },
            ])
            .unwrap();
        while !matches!(
            received.recv().await,
            Some(Event::Connecting { resuming: true })
        ) {}
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
        while sent.recv().await.unwrap()["op"] != 6 {}
        input(&tx, json!({"op":0,"t":"RESUMED","s":2,"d":{}})).await;
        loop {
            if let Event::ProjectionReady(ack) = received.recv().await.unwrap() {
                ack.send(Ok(())).unwrap();
                break;
            }
        }
        input(&tx, json!({"op":1})).await;
        // The RESUMED beat arrives first, then the requested one.
        assert_eq!(sent.recv().await.unwrap()["op"], 40);
        assert_eq!(sent.recv().await.unwrap()["op"], 40);
        assert!(sent.try_recv().is_err());
        stop.send(true).unwrap();
        task.await.unwrap().unwrap();
    }

    #[tokio::test(start_paused = true)]
    async fn stalled_voice_writer_is_bounded() {
        let (conn, _input, _output) = fake();
        for _ in 0..32 {
            conn.outgoing.try_send(json!({"fixture":true})).unwrap();
        }
        let socket = GatewaySocket::spawn(conn.clone(), &tokio::runtime::Handle::current());
        let started = tokio::time::Instant::now();
        assert!(matches!(
            send_voice_command(&socket.sender(), voice(1, Some(2), false, false)).await,
            Err(Error::Reconnect)
        ));
        assert_eq!(started.elapsed(), Duration::from_secs(5));
        drop(socket);
        assert_eq!(conn.closes.lock_recover().len(), 1);
    }

    #[test]
    fn voice_pacer_drops_repeats_and_stream_flaps_only() {
        use std::num::NonZeroU64;
        let at = tokio::time::Instant::now();
        let mut pacer = VoicePacer::default();
        let joined = voice(1, Some(2), false, false);
        assert!(pacer.allows(&joined, at));
        assert!(
            !pacer.allows(&joined, at),
            "an exact repeat never reaches the wire"
        );
        let muted = voice(1, Some(2), true, false);
        assert!(pacer.allows(&muted, at), "a real change passes at once");
        let target = StreamTarget {
            guild: NonZeroU64::new(1),
            channel: NonZeroU64::new(2).unwrap(),
            owner: NonZeroU64::new(5).unwrap(),
        };
        let start: VoiceCommand = StreamCommand::Start(target).into();
        let stop: VoiceCommand = StreamCommand::Stop(target).into();
        let watch: VoiceCommand = StreamCommand::Watch(target).into();
        assert!(
            !pacer.allows(&stop, at),
            "stopping a stream never started is dropped"
        );
        assert!(pacer.allows(&start, at));
        assert!(!pacer.allows(&start, at), "a duplicate start is dropped");
        assert!(pacer.allows(&stop, at));
        assert!(
            pacer.allows(&start, at),
            "restarting a stopped stream passes at once"
        );
        assert!(pacer.allows(&stop, at));
        assert!(pacer.allows(&watch, at));
        assert!(
            !pacer.allows(&watch, at),
            "a duplicate watch in the window is dropped"
        );
        assert!(
            pacer.allows(&stop, at),
            "unwatching passes and unregisters the watch"
        );
        assert!(
            pacer.allows(&watch, at),
            "watching again after unwatch passes"
        );
        pacer.reset();
        assert!(
            pacer.allows(&joined, at),
            "after the server drops our voice state, the same join is fresh again"
        );
    }

    #[test]
    fn server_stream_delete_lets_the_same_key_start_again_without_touching_others() {
        use std::num::NonZeroU64;
        let at = tokio::time::Instant::now();
        let mut pacer = VoicePacer::default();
        let target = StreamTarget {
            guild: NonZeroU64::new(1),
            channel: NonZeroU64::new(2).unwrap(),
            owner: NonZeroU64::new(5).unwrap(),
        };
        let other = StreamTarget {
            owner: NonZeroU64::new(6).unwrap(),
            ..target
        };
        let start: VoiceCommand = StreamCommand::Start(target).into();
        let other_start: VoiceCommand = StreamCommand::Start(other).into();
        let watch: VoiceCommand = StreamCommand::Watch(target).into();
        let joined = voice(1, Some(2), false, false);
        assert!(pacer.allows(&joined, at));
        assert!(pacer.allows(&start, at));
        assert!(pacer.allows(&other_start, at));
        assert!(!pacer.allows(&start, at), "a duplicate start is dropped");
        // The server ends this key with no local stop in between.
        assert!(pacer.stream_deleted(&target.key()));
        assert!(
            !pacer.stream_deleted(&target.key()),
            "a repeated delete of a key no longer published is a no-op"
        );
        assert!(
            pacer.allows(&start, at),
            "starting the server-ended key again passes at once"
        );
        assert!(
            !pacer.allows(&other_start, at),
            "the other stream is still tracked"
        );
        assert!(
            !pacer.allows(&joined, at),
            "mute/channel state is untouched by a stream delete"
        );
        // A deleted watch can be watched again inside the dedupe window.
        assert!(pacer.allows(&watch, at));
        assert!(!pacer.allows(&watch, at));
        assert!(pacer.stream_deleted(&target.key()));
        assert!(
            pacer.allows(&watch, at),
            "re-watching after the delete passes"
        );
        assert!(
            !pacer.stream_deleted("guild:9:9:9"),
            "a foreign key changes nothing"
        );
    }

    #[tokio::test]
    async fn server_stream_delete_through_the_queue_lets_the_same_key_start_again() {
        use std::num::NonZeroU64;
        let (conn, tx, mut sent) = fake();
        let (events, mut received) = mpsc::channel(32);
        let (stop, stop_rx) = watch::channel(false);
        let (_select, selection) = watch::channel(None);
        let (_wake, wake) = watch::channel(0);
        let (commands, command_rx) = voice_commands();
        let task = tokio::spawn(run_with_voice_commands(
            Arc::new(Connector(conn)),
            "fixture".into(),
            json!({}),
            events,
            stop_rx,
            selection,
            wake,
            command_rx,
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
        while sent.recv().await.unwrap()["op"] != 2 {}
        input(
            &tx,
            json!({"op":0,"t":"READY","s":1,"d":{"session_id":"session"}}),
        )
        .await;
        let ack = loop {
            if let Event::ProjectionReady(ack) = received.recv().await.unwrap() {
                break ack;
            }
        };
        ack.send(Ok(())).unwrap();
        let target = StreamTarget {
            guild: NonZeroU64::new(1),
            channel: NonZeroU64::new(2).unwrap(),
            owner: NonZeroU64::new(5).unwrap(),
        };
        let start: VoiceCommand = StreamCommand::Start(target).into();
        async fn next_start(sent: &mut mpsc::Receiver<Value>) -> Value {
            loop {
                let payload = sent.recv().await.unwrap();
                if payload["op"] == 18 {
                    return payload;
                }
            }
        }
        commands.send_replace(Some(start));
        next_start(&mut sent).await;
        assert!(matches!(
            received.recv().await,
            Some(Event::StreamStart(StreamStart::Written))
        ));
        // The second command was consumed but not written.
        commands.send_replace(Some(start));
        assert!(matches!(
            received.recv().await,
            Some(Event::StreamStart(StreamStart::Filtered))
        ));
        // The server ends the stream; no local stop was sent.
        input(
            &tx,
            json!({"op":0,"t":"STREAM_DELETE","s":3,"d":{"stream_key":"guild:1:2:5","reason":"user_requested"}}),
        )
        .await;
        while !matches!(received.recv().await, Some(Event::Dispatch(p)) if p.t.as_deref() == Some("STREAM_DELETE"))
        {
        }
        commands.send_replace(Some(start));
        let payload = next_start(&mut sent).await;
        assert!(matches!(
            received.recv().await,
            Some(Event::StreamStart(StreamStart::Written))
        ));
        assert_eq!(payload["d"]["channel_id"], "2");
        stop.send(true).unwrap();
        task.await.unwrap().unwrap();
    }

    #[tokio::test(start_paused = true)]
    async fn voice_commands_wait_coalesce_and_do_not_replay() {
        let (conn, tx, mut sent) = fake();
        let (events, mut received) = mpsc::channel(32);
        let (stop, stop_rx) = watch::channel(false);
        let (_select, selection) = watch::channel(None);
        let (_wake, wake) = watch::channel(0);
        let (commands, command_rx) = voice_commands();
        let task = tokio::spawn(run_with_voice_commands(
            Arc::new(Connector(conn)),
            "fixture".into(),
            json!({}),
            events,
            stop_rx,
            selection,
            wake,
            command_rx,
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
        while sent.recv().await.unwrap()["op"] != 2 {}
        // Many replacements occupy a single slot, including before READY.
        for n in 1..=1000 {
            commands.send_replace(Some(voice(1, Some(n), false, false)));
        }
        input(
            &tx,
            json!({"op":0,"t":"READY","s":1,"d":{"session_id":"session"}}),
        )
        .await;
        let ack = loop {
            if let Event::ProjectionReady(ack) = received.recv().await.unwrap() {
                break ack;
            }
        };
        // Requested heartbeat and a marker prove the decoder remains live at the barrier.
        // The READY beat arrives first, then the requested one.
        input(&tx, json!({"op":1})).await;
        assert_eq!(sent.recv().await.unwrap()["op"], 40);
        assert_eq!(sent.recv().await.unwrap()["op"], 40);
        input(&tx, json!({"op":0,"t":"MARKER","s":2,"d":{}})).await;
        while !matches!(received.recv().await, Some(Event::Dispatch(p)) if p.t.as_deref() == Some("MARKER"))
        {
        }
        assert!(sent.try_recv().is_err());
        ack.send(Ok(())).unwrap();
        assert_eq!(
            sent.recv().await.unwrap(),
            json!({"op":4,"d":{"guild_id":"1","channel_id":"1000","self_mute":false,"self_deaf":false,"self_video":false}})
        );
        for (command, expected) in [
            (
                voice(1, Some(2), false, false),
                json!({"op":4,"d":{"guild_id":"1","channel_id":"2","self_mute":false,"self_deaf":false,"self_video":false}}),
            ),
            (
                voice(1, Some(2), true, false),
                json!({"op":4,"d":{"guild_id":"1","channel_id":"2","self_mute":true,"self_deaf":false,"self_video":false}}),
            ),
            (
                voice(1, Some(2), true, true),
                json!({"op":4,"d":{"guild_id":"1","channel_id":"2","self_mute":true,"self_deaf":true,"self_video":false}}),
            ),
            (
                voice(1, None, true, true),
                json!({"op":4,"d":{"guild_id":"1","channel_id":null,"self_mute":true,"self_deaf":true,"self_video":false}}),
            ),
        ] {
            commands.send_replace(Some(command));
            assert_eq!(sent.recv().await.unwrap(), expected);
        }
        input(&tx, json!({"op":7})).await;
        while !matches!(
            received.recv().await,
            Some(Event::Connecting { resuming: true })
        ) {}
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
        while sent.recv().await.unwrap()["op"] != 6 {}
        input(&tx, json!({"op":0,"t":"RESUMED","s":3,"d":{}})).await;
        loop {
            if let Event::ProjectionReady(ack) = received.recv().await.unwrap() {
                ack.send(Ok(())).unwrap();
                break;
            }
        }
        input(&tx, json!({"op":1})).await;
        // The READY beat arrives first, then the requested one.
        assert_eq!(sent.recv().await.unwrap()["op"], 40);
        assert_eq!(sent.recv().await.unwrap()["op"], 40);
        assert!(sent.try_recv().is_err());
        stop.send(true).unwrap();
        task.await.unwrap().unwrap();
        commands.send_replace(Some(voice(1, None, false, false)));
        assert!(sent.try_recv().is_err());
    }

    #[tokio::test]
    async fn voice_initial_state_and_stop_before_projection_send_nothing() {
        let (conn, tx, mut sent) = fake();
        let (events, mut received) = mpsc::channel(32);
        let (stop, stop_rx) = watch::channel(false);
        let (_select, selection) = watch::channel(None);
        let (_wake, wake) = watch::channel(0);
        let (commands, command_rx) = voice_commands();
        let task = tokio::spawn(run_with_voice_commands(
            Arc::new(Connector(conn)),
            "fixture".into(),
            json!({}),
            events,
            stop_rx,
            selection,
            wake,
            command_rx,
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
        while sent.recv().await.unwrap()["op"] != 2 {}
        input(
            &tx,
            json!({"op":0,"t":"READY","s":1,"d":{"session_id":"session"}}),
        )
        .await;
        let ack = loop {
            if let Event::ProjectionReady(ack) = received.recv().await.unwrap() {
                break ack;
            }
        };
        input(&tx, json!({"op":1})).await;
        // The READY beat arrives first, then the requested one.
        assert_eq!(sent.recv().await.unwrap()["op"], 40);
        assert_eq!(sent.recv().await.unwrap()["op"], 40);
        assert!(sent.try_recv().is_err());
        commands.send_replace(Some(voice(1, Some(2), false, false)));
        stop.send(true).unwrap();
        drop(ack);
        task.await.unwrap().unwrap();
        assert!(sent.try_recv().is_err());
    }

    #[tokio::test]
    async fn cancelled_decode_retains_frame_and_stream() {
        use std::io::Write;
        let (conn, tx, _sent) = fake();
        let mut inbound = Inbound::new(GatewaySocket::spawn(
            conn,
            &tokio::runtime::Handle::current(),
        ))
        .unwrap();
        let (entered, wait) = tokio::sync::oneshot::channel();
        let (release, gate) = std::sync::mpsc::channel();
        inbound.decoder.as_mut().unwrap().gate = Some((entered, gate));
        let mut encoder = zstd::stream::write::Encoder::new(Vec::new(), 0).unwrap();
        encoder
            .write_all(br#"{"op":0,"s":1,"t":"FIRST","d":{}}"#)
            .unwrap();
        encoder.flush().unwrap();
        let first = std::mem::take(encoder.get_mut());
        encoder
            .write_all(br#"{"op":0,"s":2,"t":"SECOND","d":{}}"#)
            .unwrap();
        encoder.flush().unwrap();
        let second = std::mem::take(encoder.get_mut());
        tx.send(Ok(WsFrame::Binary(first))).await.unwrap();
        tokio::select! {
            result = inbound.next() => panic!("decode escaped gate: {result:?}"),
            _ = wait => {}
        }
        release.send(()).unwrap();
        tx.send(Ok(WsFrame::Binary(second))).await.unwrap();
        assert_eq!(inbound.next().await.unwrap().t.as_deref(), Some("FIRST"));
        assert_eq!(inbound.next().await.unwrap().t.as_deref(), Some("SECOND"));
    }

    #[tokio::test]
    async fn identify_ready_resume_and_auth_failure() {
        let (conn, tx, mut sent) = fake();
        let (events, mut received) = mpsc::channel(32);
        let (stop, receiver) = watch::channel(false);
        let (_selection, selection_rx) = watch::channel(None);
        let task = tokio::spawn(run(
            Arc::new(Connector(conn.clone())),
            "test-token".into(),
            json!({}),
            events,
            receiver,
            selection_rx,
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":10000}})).await;
        let identify = loop {
            let value = sent.recv().await.unwrap();
            if value["op"] == 2 {
                break value;
            }
        };
        assert_eq!(identify["op"], 2);
        input(
            &tx,
            json!({"op":0,"t":"READY","s":42,"d":{"session_id":"session"}}),
        )
        .await;
        assert!(matches!(
            received.recv().await,
            Some(Event::Connecting { resuming: false })
        ));
        assert!(matches!(received.recv().await, Some(Event::Ready)));
        assert!(matches!(received.recv().await, Some(Event::Dispatch(_))));
        if let Some(Event::ProjectionReady(ack)) = received.recv().await {
            ack.send(Ok(())).unwrap();
        } else {
            panic!("expected projection acknowledgement");
        }
        input(&tx, json!({"op":7})).await;
        assert!(matches!(received.recv().await, Some(Event::Disconnected)));
        assert!(matches!(
            received.recv().await,
            Some(Event::Connecting { resuming: true })
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":10000}})).await;
        let resume = loop {
            let value = sent.recv().await.unwrap();
            if value["op"] == 6 {
                break value;
            }
        };
        assert_eq!(resume["d"]["seq"], 42);
        assert_eq!(resume["d"]["session_id"], "session");
        tx.send(Err(TransportError::Closed {
            code: 4004,
            reason: "invalid".into(),
        }))
        .await
        .unwrap();
        assert!(matches!(task.await.unwrap(), Err(Error::AuthInvalid)));
        assert!(conn.closes.lock_recover().iter().all(|code| *code == 4000));
        drop(stop);
    }

    #[tokio::test(start_paused = true)]
    async fn rate_limit_stops_without_another_identify() {
        let (conn, tx, mut sent) = fake();
        let (events, _received) = mpsc::channel(32);
        let (_stop, receiver) = watch::channel(false);
        let (_selection, selection) = watch::channel(None);
        let task = tokio::spawn(run(
            Arc::new(Connector(conn)),
            "fixture".into(),
            json!({}),
            events,
            receiver,
            selection,
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
        while sent.recv().await.unwrap()["op"] != 2 {}
        tx.send(Err(TransportError::Closed {
            code: 4008,
            reason: String::new(),
        }))
        .await
        .unwrap();
        let result = tokio::time::timeout(Duration::from_secs(1), task)
            .await
            .unwrap()
            .unwrap();
        assert!(matches!(result, Err(Error::RateLimited)));
        tokio::time::advance(Duration::from_secs(600)).await;
        while let Ok(frame) = sent.try_recv() {
            assert_ne!(frame["op"], 2);
        }
    }

    #[tokio::test(start_paused = true)]
    async fn a_failed_projection_keeps_ready_gated_sends_closed_and_requests_a_fresh_ready() {
        let (conn, tx, mut sent) = fake();
        let (events, mut received) = mpsc::channel(32);
        let (stop, receiver) = watch::channel(false);
        let (_selection, selection_rx) = watch::channel(Some((1, 2)));
        let task = tokio::spawn(run(
            Arc::new(Connector(conn.clone())),
            "test-token".into(),
            json!({}),
            events,
            receiver,
            selection_rx,
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
        loop {
            if sent.recv().await.unwrap()["op"] == 2 {
                break;
            }
        }
        input(
            &tx,
            json!({"op":0,"t":"READY","s":42,"d":{"session_id":"session"}}),
        )
        .await;
        assert!(matches!(
            received.recv().await,
            Some(Event::Connecting { resuming: false })
        ));
        assert!(matches!(received.recv().await, Some(Event::Ready)));
        assert!(matches!(received.recv().await, Some(Event::Dispatch(_))));
        if let Some(Event::ProjectionReady(ack)) = received.recv().await {
            ack.send(Err(())).unwrap();
        } else {
            panic!("expected projection acknowledgement");
        }
        assert!(matches!(received.recv().await, Some(Event::Disconnected)));
        assert!(matches!(
            received.recv().await,
            Some(Event::Connecting { resuming: false })
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
        let identify = loop {
            let value = sent.recv().await.unwrap();
            if !matches!(value["op"].as_u64(), Some(1 | 40 | 41)) {
                break value;
            }
        };
        assert_eq!(identify["op"], 2);
        tx.send(Err(TransportError::Closed {
            code: 4004,
            reason: "invalid".into(),
        }))
        .await
        .unwrap();
        assert!(matches!(task.await.unwrap(), Err(Error::AuthInvalid)));
        drop(stop);
    }

    #[tokio::test(start_paused = true)]
    async fn three_opcode_9_rejections_stop_the_loop() {
        struct RoutedConnector(Arc<Fake>, mpsc::UnboundedSender<String>);

        #[async_trait::async_trait]
        impl WsConnector for RoutedConnector {
            async fn connect(
                &self,
                url: &str,
                _: &[HttpHeader],
                _: u32,
            ) -> Result<Arc<dyn WsConn>, TransportError> {
                self.1.send(url.to_owned()).unwrap();
                Ok(self.0.clone())
            }
        }

        let (conn, tx, mut sent) = fake();
        let (routes, mut routed) = mpsc::unbounded_channel();
        let (events, _received) = mpsc::channel(32);
        let (stop, receiver) = watch::channel(false);
        let (_selection, selection_rx) = watch::channel(None);
        let task = tokio::spawn(run(
            Arc::new(RoutedConnector(conn, routes)),
            "fixture".into(),
            json!({}),
            events,
            receiver,
            selection_rx,
        ));
        for resumable in [true, false, true] {
            assert_eq!(routed.recv().await.unwrap(), GATEWAY);
            input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
            loop {
                let payload = sent.recv().await.unwrap();
                if !matches!(payload["op"].as_u64(), Some(1 | 40 | 41)) {
                    assert_eq!(payload["op"], 2);
                    break;
                }
            }
            input(&tx, json!({"op":9,"d":resumable})).await;
        }
        assert!(matches!(task.await.unwrap(), Err(Error::InvalidSession)));
        tokio::time::advance(Duration::from_secs(600)).await;
        assert!(routed.try_recv().is_err(), "a fourth connect was attempted");
        drop(stop);
    }

    #[tokio::test(start_paused = true)]
    async fn only_a_full_minute_of_confirmed_readiness_resets_rejections() {
        for seconds in [59, 60] {
            let (conn, tx, mut sent) = fake();
            let (events, mut received) = mpsc::channel(32);
            let (_stop, receiver) = watch::channel(false);
            let (_selection, selection_rx) = watch::channel(Some((1, 2)));
            let task = tokio::spawn(run(
                Arc::new(Connector(conn)),
                "fixture".into(),
                json!({}),
                events,
                receiver,
                selection_rx,
            ));
            let attempts = if seconds == 60 { 5 } else { 3 };
            for attempt in 1..=attempts {
                while !matches!(received.recv().await.unwrap(), Event::Connecting { .. }) {}
                input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
                while sent.recv().await.unwrap()["op"] != 2 {}
                if attempt == 3 {
                    input(
                        &tx,
                        json!({"op":0,"t":"READY","s":1,"d":{"session_id":"fixture"}}),
                    )
                    .await;
                    loop {
                        if let Event::ProjectionReady(ack) = received.recv().await.unwrap() {
                            ack.send(Ok(())).unwrap();
                            break;
                        }
                    }
                    // Subscription replay proves the gateway consumed the ack.
                    while sent.recv().await.unwrap()["op"] != 37 {}
                    tokio::time::advance(Duration::from_secs(seconds)).await;
                }
                input(&tx, json!({"op":9,"d":false})).await;
            }
            assert!(matches!(task.await.unwrap(), Err(Error::InvalidSession)));
        }
    }

    #[tokio::test(start_paused = true)]
    async fn repeated_projection_errors_stop_after_three_fresh_attempts() {
        let (conn, tx, mut sent) = fake();
        let (events, mut received) = mpsc::channel(1);
        let (_stop, receiver) = watch::channel(false);
        let (_selection, selection_rx) = watch::channel(Some((1, 2)));
        let task = tokio::spawn(run(
            Arc::new(Connector(conn)),
            "fixture".into(),
            json!({}),
            events,
            receiver,
            selection_rx,
        ));
        for _ in 0..3 {
            assert!(matches!(
                received.recv().await,
                Some(Event::Connecting { resuming: false })
            ));
            input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
            loop {
                let frame = sent.recv().await.unwrap();
                if !matches!(frame["op"].as_u64(), Some(1 | 40 | 41)) {
                    assert_eq!(frame["op"], 2);
                    break;
                }
            }
            input(
                &tx,
                json!({"op":0,"t":"READY","s":1,"d":{"session_id":"fixture"}}),
            )
            .await;
            assert!(matches!(received.recv().await, Some(Event::Ready)));
            assert!(matches!(received.recv().await, Some(Event::Dispatch(_))));
            let Some(Event::ProjectionReady(ack)) = received.recv().await else {
                panic!("no barrier");
            };
            ack.send(Err(())).unwrap();
            assert!(matches!(received.recv().await, Some(Event::Disconnected)));
        }
        assert!(matches!(task.await.unwrap(), Err(Error::Protocol)));
        tokio::time::advance(Duration::from_secs(600)).await;
        assert!(received.recv().await.is_none());
    }

    #[tokio::test(start_paused = true)]
    async fn shutdown_cancels_a_full_projection_queue() {
        let (conn, tx, mut sent) = fake();
        let (events, mut received) = mpsc::channel(1);
        let (stop, receiver) = watch::channel(false);
        let (_selection, selection_rx) = watch::channel(Some((1, 2)));
        let task = tokio::spawn(run(
            Arc::new(Connector(conn)),
            "fixture".into(),
            json!({}),
            events,
            receiver,
            selection_rx,
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
        while sent.recv().await.unwrap()["op"] != 2 {}
        input(
            &tx,
            json!({"op":0,"t":"READY","s":1,"d":{"session_id":"fixture"}}),
        )
        .await;
        assert!(matches!(
            received.recv().await,
            Some(Event::Connecting { .. })
        ));
        assert!(matches!(received.recv().await, Some(Event::Ready)));
        while received.is_empty() {
            tokio::task::yield_now().await;
        }
        stop.send(true).unwrap();
        assert!(matches!(
            task.await.unwrap(),
            Ok(()) | Err(Error::Cancelled)
        ));
        assert!(matches!(received.recv().await, Some(Event::Dispatch(_))));
        assert!(received.recv().await.is_none());
    }

    #[test]
    fn the_invalid_session_budget_is_three_consecutive_rejections() {
        assert!(!invalid_session_exhausted(1));
        assert!(!invalid_session_exhausted(2));
        assert!(invalid_session_exhausted(3));
        assert!(invalid_session_exhausted(4));
    }

    async fn handshake_scenario(replay: bool) {
        let (conn, tx, mut sent) = fake();
        let (events, mut received) = mpsc::channel(32);
        let (stop, receiver) = watch::channel(false);
        let (_selection, selection_rx) = watch::channel(None);
        let task = tokio::spawn(run(
            Arc::new(Connector(conn)),
            "fixture".into(),
            json!({}),
            events,
            receiver,
            selection_rx,
        ));
        let (auth, mut attempts) = mpsc::unbounded_channel();
        let inbound = tx.clone();
        let server = tokio::spawn(async move {
            while let Some(frame) = sent.recv().await {
                match frame["op"].as_u64() {
                    Some(1 | 40) => input(&inbound, json!({"op":11})).await,
                    Some(2 | 6) => auth.send(frame["op"].clone()).unwrap(),
                    _ => {}
                }
            }
        });
        for (i, op) in [2, 2, 6, 6, 6, 2].into_iter().enumerate() {
            if replay && i == 0 {
                continue;
            }
            assert!(matches!(
                received.recv().await,
                Some(Event::Connecting { .. })
            ));
            input(&tx, json!({"op":10,"d":{"heartbeat_interval":5000}})).await;
            assert_eq!(attempts.recv().await.unwrap(), op);
            if i == 5 {
                break;
            }
            if i == 1 || (i == 2 && replay) {
                if i == 1 {
                    input(
                        &tx,
                        json!({"op":0,"t":"READY","s":1,"d":{"session_id":"fixture"}}),
                    )
                    .await;
                } else {
                    for seq in 2..6 {
                        tokio::time::sleep(Duration::from_secs(20)).await;
                        input(&tx, json!({"op":0,"t":"MESSAGE_CREATE","s":seq,"d":{}})).await;
                        assert!(matches!(received.recv().await, Some(Event::Dispatch(_))));
                    }
                    input(&tx, json!({"op":0,"t":"RESUMED","s":6,"d":{}})).await;
                }
                assert!(matches!(received.recv().await, Some(Event::Ready)));
                assert!(matches!(received.recv().await, Some(Event::Dispatch(_))));
                let Some(Event::ProjectionReady(ack)) = received.recv().await else {
                    panic!()
                };
                ack.send(Ok(())).unwrap();
                if replay && i == 2 {
                    break;
                }
                input(&tx, json!({"op":7})).await;
            }
            assert!(matches!(
                timeout(Duration::from_secs(31), received.recv()).await,
                Ok(Some(Event::Disconnected))
            ));
        }
        stop.send(true).unwrap();
        task.await.unwrap().unwrap();
        server.abort();
    }

    #[tokio::test(start_paused = true)]
    async fn handshake_stalls_despite_acks_retry_then_identify() {
        handshake_scenario(false).await;
    }

    #[tokio::test(start_paused = true)]
    async fn handshake_replay_progress_extends_deadline() {
        handshake_scenario(true).await;
    }

    #[tokio::test(start_paused = true)]
    async fn resume_failure_budget_falls_back_to_original_gateway_and_resets() {
        struct RoutedConnector(Arc<Fake>, mpsc::UnboundedSender<String>);

        #[async_trait::async_trait]
        impl WsConnector for RoutedConnector {
            async fn connect(
                &self,
                url: &str,
                _: &[HttpHeader],
                _: u32,
            ) -> Result<Arc<dyn WsConn>, TransportError> {
                self.1.send(url.to_owned()).unwrap();
                Ok(self.0.clone())
            }
        }

        async fn authenticate(tx: &Input, sent: &mut mpsc::Receiver<Value>) -> Value {
            input(tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
            loop {
                let payload = sent.recv().await.unwrap();
                if !matches!(payload["op"].as_u64(), Some(1 | 40 | 41)) {
                    return payload;
                }
            }
        }

        async fn accept_projection(received: &mut mpsc::Receiver<Event>) {
            loop {
                if let Event::ProjectionReady(ack) = received.recv().await.unwrap() {
                    ack.send(Ok(())).unwrap();
                    return;
                }
            }
        }

        let resume_address = "wss://resume.discord.gg/";
        let resume_route = resume_url(resume_address).unwrap();
        for resumed_between_failures in [false, true] {
            let (conn, tx, mut sent) = fake();
            let (routes, mut routed) = mpsc::unbounded_channel();
            let (events, mut received) = mpsc::channel(32);
            let (stop, receiver) = watch::channel(false);
            let (_selection, selection_rx) = watch::channel(None);
            let task = tokio::spawn(run(
                Arc::new(RoutedConnector(conn, routes)),
                "fixture".into(),
                json!({}),
                events,
                receiver,
                selection_rx,
            ));

            assert_eq!(routed.recv().await.unwrap(), GATEWAY);
            assert_eq!(authenticate(&tx, &mut sent).await["op"], 2);
            input(
                &tx,
                json!({"op":0,"t":"READY","s":41,"d":{
                    "session_id":"fixture-session","resume_gateway_url":resume_address
                }}),
            )
            .await;
            accept_projection(&mut received).await;
            input(&tx, json!({"op":7})).await;

            if resumed_between_failures {
                for _ in 0..2 {
                    assert_eq!(routed.recv().await.unwrap(), resume_route);
                    assert_eq!(authenticate(&tx, &mut sent).await["op"], 6);
                    input(&tx, json!({"op":7})).await;
                }
                assert_eq!(routed.recv().await.unwrap(), resume_route);
                assert_eq!(authenticate(&tx, &mut sent).await["op"], 6);
                input(&tx, json!({"op":0,"t":"RESUMED","s":42,"d":{}})).await;
                accept_projection(&mut received).await;
                input(&tx, json!({"op":7})).await;
            }

            // A close before HELLO still spends an attempt on the resume route.
            assert_eq!(routed.recv().await.unwrap(), resume_route);
            tx.send(Err(TransportError::Closed {
                code: 4000,
                reason: "fixture connection ended".into(),
            }))
            .await
            .unwrap();
            for _ in 0..2 {
                assert_eq!(routed.recv().await.unwrap(), resume_route);
                let payload = authenticate(&tx, &mut sent).await;
                assert_eq!(payload["op"], 6);
                let expected_seq = if resumed_between_failures { 42 } else { 41 };
                assert_eq!(payload["d"]["seq"], expected_seq);
                input(&tx, json!({"op":7})).await;
            }
            assert_eq!(routed.recv().await.unwrap(), GATEWAY);
            assert_eq!(authenticate(&tx, &mut sent).await["op"], 2);
            stop.send(true).unwrap();
            task.await.unwrap().unwrap();
        }
    }

    #[tokio::test]
    async fn a_thread_participant_request_rides_the_guild_subscription() {
        let (conn, tx, mut sent) = fake();
        let (events, mut received) = mpsc::channel(32);
        let (stop, receiver) = watch::channel(false);
        let (_select, selection) = watch::channel(Some((1, 2)));
        let (_wake, wake) = watch::channel(0u64);
        let (_commands, commands) = mpsc::channel(1);
        let (_presence, presence) = presence_commands();
        let (_members, members) = member_requests();
        let (thread, thread_receiver) = thread_roster_requests();
        let (_window, window) = member_window_requests();
        let task = tokio::spawn(run_with_thread_rosters(
            Arc::new(Connector(conn)),
            "token".into(),
            json!({}),
            events,
            receiver,
            selection,
            wake,
            commands,
            presence,
            members,
            thread_receiver,
            window,
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
        loop {
            if sent.recv().await.unwrap()["op"] == 2 {
                break;
            }
        }
        input(
            &tx,
            json!({"op":0,"t":"READY","s":1,"d":{"session_id":"session"}}),
        )
        .await;
        assert!(matches!(
            received.recv().await,
            Some(Event::Connecting { .. })
        ));
        assert!(matches!(received.recv().await, Some(Event::Ready)));
        assert!(matches!(received.recv().await, Some(Event::Dispatch(_))));
        if let Some(Event::ProjectionReady(ack)) = received.recv().await {
            ack.send(Ok(())).unwrap();
        } else {
            panic!("expected projection acknowledgement");
        }
        // Without a request the subscription is exactly what it was before.
        loop {
            let value = sent.recv().await.unwrap();
            if value["op"] == 37 {
                assert!(value["d"]["subscriptions"]["1"]["thread_member_lists"].is_null());
                break;
            }
        }
        thread.send_replace(Some(9));
        loop {
            let value = sent.recv().await.unwrap();
            if value["op"] == 37 {
                assert_eq!(
                    value,
                    json!({"op":37,"d":{"subscriptions":{"1":{
                        "typing":true,"activities":true,"threads":true,
                        "channels":{"2":[[0,99]]},"thread_member_lists":["9"]}}}})
                );
                break;
            }
        }
        thread.send_replace(None);
        loop {
            let value = sent.recv().await.unwrap();
            if value["op"] == 37 {
                assert_eq!(
                    value["d"]["subscriptions"]["1"]["thread_member_lists"],
                    json!([])
                );
                break;
            }
        }
        stop.send(true).unwrap();
        task.await.unwrap().unwrap();
    }

    #[tokio::test]
    async fn a_return_visit_asks_for_another_row_window_first() {
        let (conn, tx, mut sent) = fake();
        let (events, mut received) = mpsc::channel(32);
        let (stop, receiver) = watch::channel(false);
        let (select, selection) = watch::channel(Some((1, 2)));
        let (_wake, wake) = watch::channel(0u64);
        let (_commands, commands) = mpsc::channel(1);
        let (_presence, presence) = presence_commands();
        let (_members, members) = member_requests();
        let (_thread, thread_receiver) = thread_roster_requests();
        let (_window, window) = member_window_requests();
        let task = tokio::spawn(run_with_thread_rosters(
            Arc::new(Connector(conn)),
            "token".into(),
            json!({}),
            events,
            receiver,
            selection,
            wake,
            commands,
            presence,
            members,
            thread_receiver,
            window,
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
        loop {
            if sent.recv().await.unwrap()["op"] == 2 {
                break;
            }
        }
        input(
            &tx,
            json!({"op":0,"t":"READY","s":1,"d":{"session_id":"session"}}),
        )
        .await;
        assert!(matches!(
            received.recv().await,
            Some(Event::Connecting { .. })
        ));
        assert!(matches!(received.recv().await, Some(Event::Ready)));
        assert!(matches!(received.recv().await, Some(Event::Dispatch(_))));
        if let Some(Event::ProjectionReady(ack)) = received.recv().await {
            ack.send(Ok(())).unwrap();
        } else {
            panic!("expected projection acknowledgement");
        }
        let mut rows = Vec::new();
        for next in [None, Some((3, 4)), Some((1, 2))] {
            if let Some(next) = next {
                select.send_replace(Some(next));
            }
            // Each visit ends with the real window of the channel it opens.
            let (guild, channel) = next.unwrap_or((1, 2));
            loop {
                let value = sent.recv().await.unwrap();
                if value["op"] != 37 {
                    continue;
                }
                let window = value["d"]["subscriptions"][guild.to_string()]["channels"]
                    [channel.to_string()]
                .clone();
                rows.push((guild, window.clone()));
                if window == json!([[0, 99]]) {
                    break;
                }
            }
        }
        assert_eq!(
            rows,
            [
                (1, json!([[0, 99]])),
                (3, json!([[0, 99]])),
                (1, json!([[100, 199]])),
                (1, json!([[0, 99]])),
            ]
        );
        stop.send(true).unwrap();
        task.await.unwrap().unwrap();
    }

    #[tokio::test]
    async fn member_subscription_tracks_selection_and_replays_after_resume() {
        let (conn, tx, mut sent) = fake();
        let (events, mut received) = mpsc::channel(32);
        let (stop, receiver) = watch::channel(false);
        let (select, selection) = watch::channel(Some((1, 2)));
        let task = tokio::spawn(run(
            Arc::new(Connector(conn)),
            "token".into(),
            json!({}),
            events,
            receiver,
            selection,
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
        loop {
            if sent.recv().await.unwrap()["op"] == 2 {
                break;
            }
        }
        input(
            &tx,
            json!({"op":0,"t":"READY","s":1,"d":{"session_id":"session"}}),
        )
        .await;
        assert!(matches!(
            received.recv().await,
            Some(Event::Connecting { .. })
        ));
        assert!(matches!(received.recv().await, Some(Event::Ready)));
        assert!(matches!(received.recv().await, Some(Event::Dispatch(_))));
        if let Some(Event::ProjectionReady(ack)) = received.recv().await {
            ack.send(Ok(())).unwrap();
        } else {
            panic!("expected projection acknowledgement");
        }
        let expected = json!({"op":37,"d":{"subscriptions":{"1":{"typing":true,"activities":true,"threads":true,"channels":{"2":[[0,99]]}}}}});
        loop {
            let value = sent.recv().await.unwrap();
            if value["op"] == 37 {
                assert_eq!(value, expected);
                break;
            }
        }
        select.send_replace(Some((1, 5)));
        loop {
            let value = sent.recv().await.unwrap();
            if value["op"] == 37 {
                assert_eq!(
                    value["d"]["subscriptions"]["1"]["channels"],
                    json!({"5":[[0,99]]})
                );
                break;
            }
        }
        select.send_replace(Some((3, 4)));
        loop {
            let value = sent.recv().await.unwrap();
            if value["op"] == 37 {
                assert_eq!(
                    value,
                    json!({"op":37,"d":{"subscriptions":{"1":{"channels":{}},"3":{"typing":true,"activities":true,"threads":true,"channels":{"4":[[0,99]]}}}}})
                );
                break;
            }
        }
        input(&tx, json!({"op":7})).await;
        assert!(matches!(received.recv().await, Some(Event::Disconnected)));
        assert!(matches!(
            received.recv().await,
            Some(Event::Connecting { resuming: true })
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
        loop {
            if sent.recv().await.unwrap()["op"] == 6 {
                break;
            }
        }
        input(&tx, json!({"op":0,"t":"RESUMED","s":2,"d":{}})).await;
        assert!(matches!(received.recv().await, Some(Event::Ready)));
        assert!(matches!(received.recv().await, Some(Event::Dispatch(_))));
        if let Some(Event::ProjectionReady(ack)) = received.recv().await {
            ack.send(Ok(())).unwrap();
        } else {
            panic!("expected projection acknowledgement");
        }
        loop {
            let value = sent.recv().await.unwrap();
            if value["op"] == 37 {
                assert_eq!(
                    value["d"]["subscriptions"]["3"]["channels"]["4"],
                    json!([[0, 99]])
                );
                break;
            }
        }
        select.send_replace(None);
        loop {
            let value = sent.recv().await.unwrap();
            if value["op"] == 37 {
                assert_eq!(
                    value,
                    json!({"op":37,"d":{"subscriptions":{"3":{"channels":{}}}}})
                );
                break;
            }
        }
        stop.send(true).unwrap();
        task.await.unwrap().unwrap();
    }
    #[tokio::test]
    async fn projection_barrier_keeps_reading_acks_and_supervising_heartbeat() {
        let (conn, tx, mut sent) = fake();
        let (events, mut received) = mpsc::channel(32);
        let (stop, receiver) = watch::channel(false);
        let (_selection, selection) = watch::channel(None);
        let task = tokio::spawn(run(
            Arc::new(Connector(conn)),
            "fixture".into(),
            json!({}),
            events,
            receiver,
            selection,
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":100}})).await;
        while sent.recv().await.unwrap()["op"] != 2 {}
        input(
            &tx,
            json!({"op":0,"s":1,"t":"READY","d":{"session_id":"test"}}),
        )
        .await;
        let ack = loop {
            if let Some(Event::ProjectionReady(ack)) = received.recv().await {
                break ack;
            }
        };
        timeout(Duration::from_secs(2), async {
            for _ in 0..3 {
                while sent.recv().await.unwrap()["op"] != 40 {}
                input(&tx, json!({"op":11})).await;
            }
            // FIFO dispatch after the third ACK proves the ACK was actually read.
            input(&tx, json!({"op":0,"s":2,"t":"MARKER","d":{}})).await;
            loop {
                match received.recv().await.unwrap() {
                    Event::Dispatch(payload) if payload.t.as_deref() == Some("MARKER") => break,
                    Event::Disconnected => panic!("heartbeat timed out behind projection"),
                    _ => {}
                }
            }
        })
        .await
        .unwrap();
        ack.send(Ok(())).unwrap();
        stop.send(true).unwrap();
        task.await.unwrap().unwrap();
    }

    #[tokio::test(start_paused = true)]
    async fn requested_heartbeat_does_not_start_periodic_deadline() {
        let (conn, _tx, mut sent) = fake();
        let socket = GatewaySocket::spawn(conn, &tokio::runtime::Handle::current());
        let state = Arc::new(Mutex::new(HeartbeatState {
            seq: Some(7),
            awaiting_ack: false,
            ..HeartbeatState::default()
        }));
        requested_heartbeat(&socket.sender(), &state).await.unwrap();
        assert_eq!(
            sent.recv().await.unwrap(),
            json!({"op":40,"d":{"seq":7,"qos":{"active":false,"ver":31,"reasons":[]}}})
        );
        let task = tokio::spawn(heartbeat(
            socket.sender(),
            state.clone(),
            Duration::from_secs(1),
        ));
        // The next periodic tick is allowed even though the requested beat has no ACK.
        assert_eq!(
            timeout(Duration::from_secs(2), sent.recv())
                .await
                .unwrap()
                .unwrap(),
            json!({"op":40,"d":{"seq":7,"qos":{"active":false,"ver":31,"reasons":[]}}})
        );
        assert!(state.lock_recover().awaiting_ack);
        assert!(matches!(task.await.unwrap(), Err(Error::Heartbeat)));
    }

    #[tokio::test(start_paused = true)]
    async fn heartbeat_requires_ack_and_carries_latest_sequence() {
        let (conn, _tx, mut sent) = fake();
        let socket = GatewaySocket::spawn(conn, &tokio::runtime::Handle::current());
        let state = Arc::new(Mutex::new(HeartbeatState {
            seq: Some(7),
            awaiting_ack: false,
            ..HeartbeatState::default()
        }));
        let state2 = state.clone();
        let sender = socket.sender();
        let task =
            tokio::spawn(async move { heartbeat(sender, state2, Duration::from_secs(1)).await });
        assert_eq!(
            sent.recv().await.unwrap(),
            json!({"op":40,"d":{"seq":7,"qos":{"active":false,"ver":31,"reasons":[]}}})
        );
        {
            let mut state = state.lock_recover();
            state.seq = Some(8);
            state.awaiting_ack = false;
        }
        assert_eq!(
            sent.recv().await.unwrap(),
            json!({"op":40,"d":{"seq":8,"qos":{"active":false,"ver":31,"reasons":[]}}})
        );
        assert!(matches!(task.await.unwrap(), Err(Error::Heartbeat)));
    }
    #[tokio::test]
    async fn cancellation_ends_blocked_receive_and_closes_socket() {
        let (conn, _tx, _sent) = fake();
        let (events, mut rx) = mpsc::channel(1);
        let (stop, receiver) = watch::channel(false);
        let (_selection, selection_rx) = watch::channel(None);
        let task = tokio::spawn(run(
            Arc::new(Connector(conn.clone())),
            "token".into(),
            json!({}),
            events,
            receiver,
            selection_rx,
        ));
        rx.recv().await.unwrap();
        tokio::task::yield_now().await;
        stop.send(true).unwrap();
        timeout(Duration::from_secs(1), task)
            .await
            .unwrap()
            .unwrap()
            .unwrap();
        assert_eq!(*conn.closes.lock_recover(), vec![4000]);
    }
    #[tokio::test(start_paused = true)]
    async fn lifecycle_probe_ack_timeout_resume_and_shutdown() {
        let (conn, tx, mut sent) = fake();
        let (events, mut received) = mpsc::channel(32);
        let (stop, receiver) = watch::channel(false);
        let (_selection, selection) = watch::channel(Some((1, 2)));
        let (wake, wake_rx) = watch::channel(0);
        let task = tokio::spawn(run_with_liveness(
            Arc::new(Connector(conn.clone())),
            "fixture".into(),
            json!({}),
            events,
            receiver,
            selection,
            wake_rx,
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
        while sent.recv().await.unwrap()["op"] != 2 {}
        input(
            &tx,
            json!({"op":0,"t":"READY","s":42,"d":{"session_id":"fixture"}}),
        )
        .await;
        loop {
            if let Event::ProjectionReady(ack) = received.recv().await.unwrap() {
                ack.send(Ok(())).unwrap();
                break;
            }
        }
        while sent.recv().await.unwrap()["op"] != 37 {}
        wake.send(1).unwrap();
        while sent.recv().await.unwrap()["op"] != 40 {}
        input(&tx, json!({"op":11})).await;
        // FIFO dispatch is a barrier proving ACK was consumed before advancing time.
        input(&tx, json!({"op":0,"t":"FIXTURE","s":43,"d":{}})).await;
        while !matches!(received.recv().await, Some(Event::Dispatch(_))) {}
        tokio::time::advance(Duration::from_secs(5)).await;
        tokio::task::yield_now().await;
        assert!(!task.is_finished());
        wake.send(2).unwrap();
        while sent.recv().await.unwrap()["op"] != 40 {}
        tokio::time::advance(Duration::from_secs(4)).await;
        wake.send(3).unwrap(); // Coalescing must not postpone the original deadline.
        tokio::time::advance(Duration::from_secs(1)).await;
        assert!(matches!(received.recv().await, Some(Event::Disconnected)));
        assert!(matches!(
            received.recv().await,
            Some(Event::Connecting { resuming: true })
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
        while sent.recv().await.unwrap()["op"] != 6 {}
        wake.send(4).unwrap();
        while sent.recv().await.unwrap()["op"] != 40 {}
        stop.send(true).unwrap();
        task.await.unwrap().unwrap();
        assert!(!conn.closes.lock_recover().is_empty());
    }

    #[tokio::test(start_paused = true)]
    async fn stop_flushes_queued_voice_leave_before_closing_socket() {
        let (conn, tx, mut sent) = fake();
        let (events, mut received) = mpsc::channel(32);
        let (stop, stop_rx) = watch::channel(false);
        let (_select, selection) = watch::channel(None);
        let (_wake, wake) = watch::channel(0);
        let (commands, command_rx) = mpsc::channel(16);
        let (_presence, presence_rx) = presence_commands();
        let (_members, members_rx) = member_requests();
        let task = tokio::spawn(run_with_voice_queue_presence_and_members(
            Arc::new(Connector(conn.clone())),
            "fixture".into(),
            json!({}),
            events,
            stop_rx,
            selection,
            wake,
            command_rx,
            presence_rx,
            members_rx,
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":60000}})).await;
        assert_eq!(sent.recv().await.unwrap()["op"], 2);
        input(
            &tx,
            json!({"op":0,"t":"READY","s":1,"d":{"session_id":"s"}}),
        )
        .await;
        loop {
            if let Event::ProjectionReady(ack) = received.recv().await.unwrap() {
                ack.send(Ok(())).unwrap();
                break;
            }
        }
        // Enter a DM call first so the gateway is ready and in an active call.
        commands
            .try_send(vec![VoiceCommand {
                channel_id: NonZeroU64::new(42),
                ..VoiceCommand::default()
            }])
            .unwrap();
        let join = loop {
            let frame = sent.recv().await.unwrap();
            if frame["op"] == 4 {
                break frame;
            }
        };
        assert_eq!(join["d"]["channel_id"], "42");
        // Queue a stale join + a DM leave right before stopping (same tick as quit).
        commands
            .try_send(vec![
                VoiceCommand {
                    channel_id: NonZeroU64::new(99),
                    ..VoiceCommand::default()
                },
                VoiceCommand {
                    guild_id: None,
                    channel_id: None,
                    self_mute: false,
                    self_deaf: false,
                    ..VoiceCommand::default()
                },
            ])
            .unwrap();
        stop.send(true).unwrap();
        task.await.unwrap().unwrap();
        let mut saw_leave = false;
        while let Ok(frame) = sent.try_recv() {
            if frame["op"] == 4 {
                assert!(
                    frame["d"]["channel_id"].is_null(),
                    "shutdown must only flush leave commands, not stale joins: {frame}"
                );
                saw_leave = true;
            }
        }
        assert!(saw_leave, "queued voice leave must be written before close");
        assert!(!conn.closes.lock_recover().is_empty());
    }

    #[test]
    fn voice_pacer_resets_on_call_delete_foreign_session_and_channel_move() {
        let at = tokio::time::Instant::now();
        let mut pacer = VoicePacer::default();
        let dm_join = direct(42, false, false);
        assert!(pacer.allows(&dm_join, at));
        assert!(!pacer.allows(&dm_join, at));
        // Foreign DM call delete does not reset our call.
        pacer.call_deleted(99);
        assert!(!pacer.allows(&dm_join, at));
        // Our DM call delete resets the pacer so redialling passes immediately.
        pacer.call_deleted(42);
        assert!(pacer.allows(&dm_join, at));

        // Another device taking over the call (session_changed = true) resets the pacer.
        pacer.own_voice_state_changed(Some(42), true);
        assert!(pacer.allows(&dm_join, at));

        // A moderator moving us to another channel resets the pacer.
        let guild_join = voice(1, Some(10), false, false);
        assert!(pacer.allows(&guild_join, at));
        pacer.own_voice_state_changed(Some(20), false);
        assert!(pacer.allows(&guild_join, at));
    }

    #[tokio::test(start_paused = true)]
    async fn own_user_id_survives_gateway_resume_so_server_kick_resets_pacer() {
        let (conn, tx, mut sent) = fake();
        let (events, mut received) = mpsc::channel(32);
        let (stop, stop_rx) = watch::channel(false);
        let (_select, selection) = watch::channel(None);
        let (_wake, wake) = watch::channel(0);
        let (commands, command_rx) = mpsc::channel(16);
        let task = tokio::spawn(run_with_voice_queue(
            Arc::new(Connector(conn)),
            "fixture".into(),
            json!({}),
            events,
            stop_rx,
            selection,
            wake,
            command_rx,
        ));
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
        while sent.recv().await.unwrap()["op"] != 2 {}
        input(
            &tx,
            json!({"op":0,"t":"READY","s":1,"d":{"session_id":"s1","user":{"id":"777"}}}),
        )
        .await;
        loop {
            if let Event::ProjectionReady(ack) = received.recv().await.unwrap() {
                ack.send(Ok(())).unwrap();
                break;
            }
        }
        while sent.recv().await.unwrap()["op"] != 40 {}

        // Trigger a transient reconnect + RESUMED (no second READY!).
        input(&tx, json!({"op":7})).await;
        while !matches!(received.recv().await, Some(Event::Disconnected)) {}
        while !matches!(
            received.recv().await,
            Some(Event::Connecting { resuming: true })
        ) {}
        input(&tx, json!({"op":10,"d":{"heartbeat_interval":300000}})).await;
        while sent.recv().await.unwrap()["op"] != 6 {}
        input(&tx, json!({"op":0,"t":"RESUMED","s":2,"d":{}})).await;
        loop {
            if let Event::ProjectionReady(ack) = received.recv().await.unwrap() {
                ack.send(Ok(())).unwrap();
                break;
            }
        }
        while sent.recv().await.unwrap()["op"] != 40 {}

        // Join channel 2 after RESUMED, get kicked by server, then rejoin channel 2.
        commands
            .try_send(vec![voice(1, Some(2), false, false)])
            .unwrap();
        assert_eq!(sent.recv().await.unwrap()["d"]["channel_id"], "2");

        input(
            &tx,
            json!({"op":0,"t":"VOICE_STATE_UPDATE","s":3,"d":{"guild_id":"1","channel_id":null,"user_id":"777","session_id":"s1"}}),
        )
        .await;
        // Wait until the gateway consumes the dispatch.
        while !matches!(
            received.recv().await,
            Some(Event::Dispatch(p)) if p.t.as_deref() == Some("VOICE_STATE_UPDATE")
        ) {}

        commands
            .try_send(vec![voice(1, Some(2), false, false)])
            .unwrap();
        let rejoined = tokio::time::timeout(Duration::from_secs(2), sent.recv())
            .await
            .expect("rejoin after post-RESUMED kick must not be dropped by VoicePacer")
            .unwrap();
        assert_eq!(rejoined["op"], 4);
        assert_eq!(rejoined["d"]["channel_id"], "2");

        stop.send(true).unwrap();
        task.await.unwrap().unwrap();
    }

    #[test]
    fn resume_endpoint_cannot_exfiltrate_credentials() {
        assert!(
            resume_url("wss://gateway-us-east1.discord.gg")
                .unwrap()
                .contains("compress=zstd-stream")
        );
        for url in [
            "wss://discord.gg.evil.test",
            "ws://gateway.discord.gg",
            "wss://user@gateway.discord.gg",
            "wss://gateway.discord.gg:8443",
        ] {
            assert!(resume_url(url).is_err());
        }
    }
    #[test]
    fn compressed_payloads_and_invalid_json() {
        let mut decoder = Decoder::new().unwrap().unwrap();
        let data = br#"{"op":10,"d":{"heartbeat_interval":41250}}"#;
        let compressed = zstd::stream::encode_all(data.as_slice(), 0).unwrap();
        assert_eq!(decoder.decode(WsFrame::Binary(compressed)).unwrap().op, 10);
        assert!(decoder.decode(WsFrame::Text("not JSON".into())).is_err());
    }
    #[test]
    fn compressed_payload_of_exact_chunk_multiple() {
        use std::io::Write;
        let mut decoder = Decoder::new().unwrap().unwrap();
        let mut encoder = zstd::stream::write::Encoder::new(Vec::new(), 0).unwrap();
        for size in [65_536, 2 * 65_536] {
            let prefix = br#"{"op":0,"s":1,"t":"BIG","d":{"x":""#;
            let suffix = br#""}}"#;
            let mut data = prefix.to_vec();
            data.resize(size - suffix.len(), b'a');
            data.extend_from_slice(suffix);
            assert_eq!(data.len(), size);
            encoder.write_all(&data).unwrap();
            encoder.flush().unwrap();
            let frame = std::mem::take(encoder.get_mut());
            assert_eq!(
                decoder.decode(WsFrame::Binary(frame)).unwrap().t.as_deref(),
                Some("BIG")
            );
        }
    }

    #[test]
    fn member_ranges_keep_the_top_and_the_two_newest_chunks() {
        assert_eq!(member_ranges(0), [[0, 99]]);
        assert_eq!(member_ranges(1), [[0, 99], [100, 199]]);
        assert_eq!(member_ranges(4), [[0, 99], [300, 399], [400, 499]]);
    }

    #[tokio::test]
    async fn scrolling_resubscribes_ranges_and_a_retry_drops_the_newest_first() {
        let (conn, _input, mut sent) = fake();
        let socket = GatewaySocket::spawn(conn, &tokio::runtime::Handle::current());
        let sender = socket.sender();
        let (_selection, selection) = watch::channel(None);
        let (_thread, thread) = thread_roster_requests();
        let (_window, window) = member_window_requests();
        let mut subscription = Subscription {
            selection,
            sent: None,
            thread,
            sent_thread: None,
            window,
            sent_window: None,
            asked: Default::default(),
            wake: watch::channel(0).1,
            probe: watch::channel(None).0,
        };
        let window = |channel_id, chunk, attempt| {
            Some(MemberWindow {
                channel_id,
                chunk,
                attempt,
            })
        };
        let ranges = |frame: &Value| frame["d"]["subscriptions"]["1"]["channels"]["2"].clone();
        let mut ask = async |w| {
            update_selection(&sender, &mut subscription, Some((1, 2)), None, w, false)
                .await
                .unwrap();
        };
        ask(None).await;
        assert_eq!(ranges(&sent.recv().await.unwrap()), json!([[0, 99]]));
        ask(window(2, 1, 0)).await;
        assert_eq!(
            ranges(&sent.recv().await.unwrap()),
            json!([[0, 99], [100, 199]])
        );
        // The same window sends nothing.
        ask(window(2, 1, 0)).await;
        ask(window(2, 1, 1)).await;
        assert_eq!(ranges(&sent.recv().await.unwrap()), json!([[0, 99]]));
        assert_eq!(
            ranges(&sent.recv().await.unwrap()),
            json!([[0, 99], [100, 199]])
        );
        // Another channel's window does not apply.
        ask(window(9, 3, 0)).await;
        assert_eq!(ranges(&sent.recv().await.unwrap()), json!([[0, 99]]));
    }
}
