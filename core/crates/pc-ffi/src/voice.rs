use pc_model::locks::LockRecover;
mod access;
pub use access::VoiceAccess;
mod screen;
use crate::{CoreError, PaneClient, rt};
use pc_voice::runtime::{ConnectionInfo, ReceivedUserPcm, Status, VoiceRuntime};
#[cfg(test)]
use pc_voice::video::{SendError, VideoReceiver, VideoSender};
pub use screen::{VoiceScreenQuality, VoiceScreenState};
use std::collections::HashMap;
use std::num::NonZeroU64;
use std::sync::{Arc, Mutex};

#[derive(Clone, uniffi::Record)]
pub struct VoiceSnapshot {
    pub generation: u64,
    pub guild: Option<u64>,
    pub channel: Option<u64>,
    pub phase: String,
    pub muted: bool,
    pub deafened: bool,
    /// Restrictions from the active voice state, separate from user preferences.
    pub access: VoiceAccess,
    pub video_grant: Option<u64>,
    pub server_input_blocked: bool,
    pub server_output_blocked: bool,
    /// Local flags have not yet been enqueued for the Gateway. False does
    /// not imply that Discord has confirmed the flags.
    pub controls_pending: bool,
    pub error: Option<String>,
    /// The region the voice server named, derived from its endpoint host. Empty
    /// until the call connects, and empty for an endpoint with no usable label.
    pub region: Option<String>,
    pub video: VoiceVideoState,
    pub screen: VoiceScreenState,
    /// Facts about the live voice connection, for the connection-info popover.
    #[uniffi(default)]
    pub connection: VoiceConnectionInfo,
}
/// What the voice connection reports about itself. Empty until the voice WebSocket opens.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct VoiceConnectionInfo {
    /// Round trip of the last acknowledged voice gateway heartbeat, in milliseconds.
    #[uniffi(default)]
    pub ping_ms: Option<u32>,
    /// The voice server host the gateway handed over, without credentials.
    #[uniffi(default)]
    pub endpoint: Option<String>,
    /// The transport encryption mode, e.g. `aead_aes256_gcm_rtpsize`.
    #[uniffi(default)]
    pub encryption_mode: Option<String>,
    /// The DAVE protocol version; zero when the call is not end-to-end encrypted.
    #[uniffi(default)]
    pub dave_protocol: u16,
    /// The voice privacy code of the current DAVE group, which every participant can compare.
    #[uniffi(default)]
    pub privacy_code: Option<String>,
}
/// Video signalling for the current call. `ready` requires a connected DAVE video transport.
#[derive(Clone, Debug, Default, PartialEq, Eq, uniffi::Record)]
pub struct VoiceVideoState {
    pub ready: bool,
    pub ssrc: Option<u32>,
    pub sink_wants: Option<u32>,
}
#[derive(Clone, uniffi::Record)]
pub struct VoicePcmFrame {
    pub generation: u64,
    pub samples: Vec<i16>,
}
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct VoiceUserPcmFrame {
    pub generation: u64,
    pub user_id: u64,
    pub samples: Vec<i16>,
}
/// One encoded video frame received from a remote speaker, in Annex-B form.
/// `codec` is the signalling name (`H264` or `H265`) of the stream it came
/// from; no decoder is attached.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct VoiceVideoFrame {
    pub generation: u64,
    pub user_id: u64,
    /// The RTP timestamp every packet of the frame carried.
    pub timestamp: u32,
    pub codec: String,
    pub data: Vec<u8>,
}

/// What the camera or screen encoder should do, from the server feedback.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Record)]
pub struct VoiceVideoControl {
    /// Target bitrate in bits per second.
    pub bitrate: u32,
    /// A receiver asked for a new keyframe.
    pub keyframe: bool,
}

impl From<pc_voice::runtime::VideoControl> for VoiceVideoControl {
    fn from(control: pc_voice::runtime::VideoControl) -> Self {
        Self {
            bitrate: control.bitrate,
            keyframe: control.keyframe,
        }
    }
}

#[derive(Default, PartialEq, Eq, Clone, Copy)]
struct ServerAudio {
    muted: bool,
    deafened: bool,
    suppressed: bool,
    request_pending: bool,
}

impl ServerAudio {
    fn input_blocked(self) -> bool {
        self.muted || self.deafened || self.suppressed || self.request_pending
    }

    fn update(&mut self, data: &serde_json::Value) {
        // Partial updates and the self_* echo cannot relax a server restriction.
        for (key, flag) in [
            ("mute", &mut self.muted),
            ("deaf", &mut self.deafened),
            ("suppress", &mut self.suppressed),
        ] {
            if let Some(value) = data[key].as_bool() {
                *flag = value;
            }
        }
        // An unsuppressed Stage invitation still needs explicit acceptance.
        // Match StageRole.canSpeak; only an explicit null clears the request.
        if let Some(value) = data.get("request_to_speak_timestamp") {
            self.request_pending = !value.is_null();
        }
    }
}

#[derive(Default)]
struct State {
    generation: u64,
    /// Guild, channel and user of the current call. The guild is empty for a
    /// direct-message call, which is identified by its channel alone.
    target: Option<(Option<u64>, u64, u64)>,
    session: Option<pc_voice::Secret>,
    server: Option<(String, pc_voice::Secret)>,
    connecting: bool,
    runtime: Option<VoiceRuntime>,
    /// SSRC to user, learned from the speaking opcode for the current call.
    users: HashMap<u32, u64>,
    #[cfg(test)]
    video: Option<pc_voice::VideoState>,
    #[cfg(test)]
    video_transport: Option<Arc<tokio::sync::Mutex<VideoTransport>>>,
    #[cfg(test)]
    video_receive: Option<VideoReceiver>,
    /// The region of the connected voice server, learned from the endpoint the
    /// gateway handed over. Cleared with the rest of the call.
    region: Option<String>,
    muted: bool,
    deafened: bool,
    access: VoiceAccess,
    server_audio: ServerAudio,
    video_permitted: bool,
    video_epoch: u64,
    video_commands: Option<tokio::sync::mpsc::WeakSender<Vec<pc_gateway::VoiceCommand>>>,
    /// Local control flags whose voice-state update could not be queued yet.
    /// Only the newest flags are kept, for the current generation; a later
    /// successful join, camera or stream command — or the scheduled sync —
    /// carries them instead of replaying each intermediate toggle.
    controls_pending: bool,
    /// A bounded task is already waiting for queue capacity to flush
    /// `controls_pending`, so repeated toggles do not stack sync tasks.
    controls_sync_scheduled: bool,
    /// The legacy stream flag from set_self_stream, carried beside Go Live state.
    streaming: bool,
    /// Whether the app can hardware-decode HEVC, reported by Swift before a
    /// call joins. A device capability, so it survives call teardown; it only
    /// takes effect on legs connected after it is set.
    hevc_receive: bool,
    camera_announced: Option<bool>,
    screen: screen::ScreenSessions,
    /// Leave/stop batch deferred while the main gateway is transiently disconnected
    /// so it can be flushed immediately once the gateway resumes.
    pending_leave: Option<Vec<pc_gateway::VoiceCommand>>,
    error: Option<String>,
    task: Option<tokio::task::JoinHandle<()>>,
}
impl State {
    fn input_blocked(&self) -> bool {
        self.announced_mute() || self.deafened || self.server_audio.input_blocked()
    }

    fn output_blocked(&self) -> bool {
        self.deafened || self.server_audio.deafened
    }

    fn voice_ready(&self) -> bool {
        self.runtime
            .as_ref()
            .is_some_and(|runtime| runtime.status() == Status::Connected)
    }
}
/// The video send path for one call. The transport key is installed once and the
/// same sender is reused for every frame, so the nonce counter advances instead
/// of restarting.
#[cfg(test)]
struct VideoTransport {
    sender: pc_voice::aead::SenderOwner,
    generation: u64,
    stream: VideoSender,
}
#[cfg(test)]
impl VideoTransport {
    async fn send(&mut self, frame: &[u8]) -> Result<usize, SendError> {
        let sender = self
            .sender
            .sender(self.generation)
            .ok_or(SendError::NotReady)?;
        self.stream.send_frame(sender, frame).await
    }
}
#[derive(Default)]
pub(crate) struct VoiceCoordinator {
    session_diagnostics: Option<Arc<crate::diagnostics::Diagnostics>>,
    state: Mutex<State>,
    /// Handshake milestones for the app log, drained by `take_voice_diagnostics`. They
    /// name which step happened, never a token, session id or endpoint.
    diagnostics: Mutex<std::collections::VecDeque<String>>,
}
/// How many unread diagnostic lines are kept; older ones are dropped.
const DIAGNOSTIC_LIMIT: usize = 64;
/// Whether a payload carries a non-empty string under `key`, without exposing it.
fn present(v: &serde_json::Value, key: &str) -> &'static str {
    if v.get(key)
        .and_then(serde_json::Value::as_str)
        .is_some_and(|value| !value.is_empty())
    {
        "present"
    } else {
        "missing"
    }
}
/// The reason a join gave up: which half of the handshake never arrived.
fn timeout_message(s: &State) -> &'static str {
    match (s.session.is_some(), s.server.is_some()) {
        (false, false) => "Voice connection timed out (no voice session or server from Discord)",
        (false, true) => "Voice connection timed out (no voice session from Discord)",
        (true, false) => "Voice connection timed out (no voice server from Discord)",
        (true, true) => "Voice connection timed out",
    }
}
fn id(v: &serde_json::Value, key: &str) -> Option<u64> {
    v.get(key)?.as_str()?.parse().ok()
}
/// Record the SSRC a speaking payload attributes to a user. Payloads that name a
/// different guild or channel, or that carry a zero identifier, are ignored. A
/// direct-message call has no guild, so any payload naming one is foreign.
fn learn_ssrc(s: &mut State, guild: Option<u64>, channel: u64, d: &serde_json::Value) {
    if id(d, "guild_id").is_some_and(|g| Some(g) != guild)
        || id(d, "channel_id").is_some_and(|c| c != channel)
    {
        return;
    }
    let Some(user) = id(d, "user_id").filter(|u| *u != 0) else {
        return;
    };
    let Some(ssrc) = d
        .get("ssrc")
        .and_then(serde_json::Value::as_u64)
        .and_then(|ssrc| u32::try_from(ssrc).ok())
        .filter(|ssrc| *ssrc != 0)
    else {
        return;
    };
    s.users.insert(ssrc, user);
}
/// The endpoint host, without a port, plus what the voice connection measured. The token
/// stays inside `server`; only the host is exposed.
fn connection_info(s: &State) -> VoiceConnectionInfo {
    let endpoint = s.server.as_ref().map(|(endpoint, _)| {
        let bare = endpoint
            .split_once("://")
            .map_or(endpoint.as_str(), |(_, rest)| rest)
            .split(['/', '?', '#'])
            .next()
            .unwrap_or(endpoint.as_str());
        bare.rsplit_once(':')
            .map_or(bare, |(host, _)| host)
            .to_owned()
    });
    let stats = s
        .runtime
        .as_ref()
        .and_then(VoiceRuntime::connection_stats)
        .unwrap_or_default();
    VoiceConnectionInfo {
        ping_ms: stats.gateway_rtt_ms,
        endpoint,
        encryption_mode: stats.encryption_mode,
        // Only a ready group is reported as end-to-end encrypted: while a
        // transition is negotiating (or none is negotiated) the panel must
        // not present the previous group's protocol or privacy code.
        dave_protocol: if stats.dave_ready {
            stats.dave_protocol
        } else {
            0
        },
        privacy_code: stats.privacy_code,
    }
}
fn map_user_frames(generation: u64, frames: Vec<ReceivedUserPcm>) -> Vec<VoiceUserPcmFrame> {
    frames
        .into_iter()
        .map(|frame| VoiceUserPcmFrame {
            generation,
            user_id: frame.user_id,
            samples: frame.samples,
        })
        .collect()
}
#[cfg(test)]
fn video_state(video: Option<pc_voice::VideoState>) -> VoiceVideoState {
    video.map_or_default(|v| VoiceVideoState {
        ready: false,
        ssrc: Some(v.ssrc),
        sink_wants: v.sink_wants,
    })
}
impl VoiceCoordinator {
    pub(crate) fn with_diagnostics(diagnostics: Arc<crate::diagnostics::Diagnostics>) -> Self {
        Self {
            session_diagnostics: Some(diagnostics),
            ..Self::default()
        }
    }

    fn note(&self, line: String) {
        let mut lines = self.diagnostics.lock_recover();
        if lines.len() == DIAGNOSTIC_LIMIT {
            lines.pop_front();
        }
        lines.push_back(line);
    }
    fn take_diagnostics(&self) -> Vec<String> {
        self.diagnostics.lock_recover().drain(..).collect()
    }
    fn clear(s: &mut State) {
        pc_identity::set_rtc_connected(false);
        if let Some(task) = s.task.take() {
            task.abort();
        }
        if let Some(mut runtime) = s.runtime.take() {
            runtime.shutdown();
        }
        s.generation = s.generation.wrapping_add(1);
        s.target = None;
        s.session = None;
        s.server = None;
        s.connecting = false;
        s.users.clear();
        #[cfg(test)]
        {
            s.video = None;
            s.video_transport = None;
            s.video_receive = None;
        }
        s.region = None;
        s.access = VoiceAccess::default();
        s.server_audio = ServerAudio::default();
        s.video_permitted = false;
        s.video_epoch = 0;
        s.video_commands = None;
        // A new call starts with no screen share, whatever the last one was doing.
        s.streaming = false;
        s.controls_pending = false;
        s.controls_sync_scheduled = false;
        s.camera_announced = None;
        s.screen = screen::ScreenSessions::default();
        s.error = None;
    }
    pub(crate) fn reset(&self) {
        let mut state = self.state.lock_recover();
        state.pending_leave = None;
        Self::clear(&mut state);
    }
    /// On a transient gateway disconnect, keep an already-established RTC media
    /// session alive across RESUME, but clear a half-finished join handshake that
    /// never established a media runtime.
    pub(crate) fn reset_unconnected(&self) {
        let mut state = self.state.lock_recover();
        if state.runtime.is_none() {
            Self::clear(&mut state);
        }
    }
    /// Clears local voice state and returns any gateway leave/stop commands needed
    /// to end an active call before the session shuts down.
    pub(crate) fn take_leave_and_reset(&self) -> Vec<pc_gateway::VoiceCommand> {
        let mut state = self.state.lock_recover();
        let mut batch = state.pending_leave.take().unwrap_or_default();
        batch.extend(state.screen.stops());
        if let Some((guild, _, _)) = state.target {
            batch.push(command(guild, None, state.muted, state.deafened, false));
        }
        Self::clear(&mut state);
        batch
    }
    /// Flushes any leave or control update that happened while the main gateway
    /// was transiently disconnected and has now resumed.
    pub(crate) fn flush_after_resume(
        self: &Arc<Self>,
        commands: &tokio::sync::mpsc::Sender<Vec<pc_gateway::VoiceCommand>>,
    ) {
        let mut state = self.state.lock_recover();
        if let Some(leave) = state.pending_leave.take() {
            match commands.try_send(leave) {
                Ok(()) => {}
                Err(tokio::sync::mpsc::error::TrySendError::Full(leave)) => {
                    let owner = Arc::downgrade(self);
                    let commands = commands.clone();
                    let generation = state.generation;
                    state.task = Some(rt().spawn(async move {
                        if let Ok(Ok(permit)) = tokio::time::timeout(
                            std::time::Duration::from_secs(5),
                            commands.reserve(),
                        )
                        .await
                            && let Some(owner) = owner.upgrade()
                            && owner.state.lock_recover().generation == generation
                        {
                            permit.send(leave);
                        }
                    }));
                }
                Err(tokio::sync::mpsc::error::TrySendError::Closed(_)) => {}
            }
            return;
        }
        if state.controls_pending && !Self::try_flush_controls_locked(&mut state, commands) {
            self.schedule_controls_sync(&mut state, commands.clone());
        }
    }
    #[cfg(test)]
    fn reset_if_generation(&self, generation: u64) {
        let mut state = self.state.lock_recover();
        if state.generation == generation {
            Self::clear(&mut state);
        }
    }
    #[cfg(test)]
    fn join(self: &Arc<Self>, guild: Option<u64>, channel: u64, user: u64) {
        let mut state = self.state.lock_recover();
        self.join_locked(&mut state, guild, channel, user);
        state.video_permitted = true;
    }
    fn arm_handshake_timeout(self: &Arc<Self>, s: &mut State) {
        if let Some(task) = s.task.take() {
            task.abort();
        }
        let generation = s.generation;
        let owner = Arc::downgrade(self);
        s.task = Some(rt().spawn(async move {
            tokio::time::sleep(std::time::Duration::from_secs(20)).await;
            if let Some(owner) = owner.upgrade() {
                let mut s = owner.state.lock_recover();
                if s.generation == generation && s.runtime.is_none() {
                    let message = timeout_message(&s);
                    s.connecting = false;
                    s.session = None;
                    s.server = None;
                    // Noted under the state lock, so a reader that sees the error also sees why.
                    owner.note(format!("join timed out: {message}"));
                    s.error = Some(message.into());
                }
            }
        }));
    }
    fn join_locked(self: &Arc<Self>, s: &mut State, guild: Option<u64>, channel: u64, user: u64) {
        s.pending_leave = None;
        Self::clear(s);
        pc_identity::set_rtc_connected(true);
        s.target = Some((guild, channel, user));
        self.arm_handshake_timeout(s);
    }
    /// The one voice-state update carrying the current local control flags.
    fn controls_command(s: &State, guild: Option<u64>, channel: u64) -> pc_gateway::VoiceCommand {
        pc_gateway::VoiceCommand {
            self_video: s.camera_announced,
            ..command(
                guild,
                Some(channel),
                s.announced_mute(),
                s.deafened,
                s.streaming || s.screen.advertised(),
            )
        }
    }
    /// Closes the local microphone gate under the state lock, before any
    /// signalling is attempted. `submit_voice_pcm` checks the same flags
    /// under the same lock, so no frame submitted after this call can reach
    /// the runtime. Queued microphone samples are dropped by `runtime.mute`;
    /// deafening also drops queued playback and disables watched-screen PCM
    /// without stopping the separate Go Live publication audio.
    fn apply_controls_locked(s: &mut State, muted: bool, deafened: bool) {
        let was_deafened = s.output_blocked();
        s.muted = muted;
        s.deafened = deafened;
        Self::apply_audio_gates_locked(s, was_deafened);
    }

    fn apply_audio_gates_locked(s: &mut State, was_deafened: bool) {
        let muted = s.input_blocked();
        let deafened = s.output_blocked();
        if let Some(runtime) = &mut s.runtime {
            runtime.mute(muted);
            if deafened || was_deafened {
                while runtime.try_receive_pcm().is_some() {}
                while runtime.try_receive_pcm_per_user().is_some() {}
            }
        }
        if was_deafened != deafened {
            s.screen.set_pcm_enabled(!deafened);
        }
    }
    /// Tries to queue the newest pending control flags at once. A queued
    /// command clears the pending marker because it carries the full flags.
    fn try_flush_controls_locked(
        s: &mut State,
        commands: &tokio::sync::mpsc::Sender<Vec<pc_gateway::VoiceCommand>>,
    ) -> bool {
        if !s.controls_pending {
            return true;
        }
        let Some((guild, channel, _)) = s.target else {
            s.controls_pending = false;
            return true;
        };
        match commands.try_send(vec![Self::controls_command(s, guild, channel)]) {
            Ok(()) => {
                s.controls_pending = false;
                true
            }
            Err(_) => false,
        }
    }
    /// Waits a bounded time for queue capacity, then sends the flags that are
    /// newest at send time — never a captured intermediate toggle. On timeout
    /// or a closed queue the pending marker stays, so the next explicit
    /// controls, camera or stream update reschedules the sync.
    fn schedule_controls_sync(
        self: &Arc<Self>,
        s: &mut State,
        commands: tokio::sync::mpsc::Sender<Vec<pc_gateway::VoiceCommand>>,
    ) {
        if !s.controls_pending || s.controls_sync_scheduled {
            return;
        }
        s.controls_sync_scheduled = true;
        let generation = s.generation;
        let coordinator = Arc::downgrade(self);
        rt().spawn(async move {
            let permit =
                tokio::time::timeout(std::time::Duration::from_secs(5), commands.reserve()).await;
            let Some(owner) = coordinator.upgrade() else {
                return;
            };
            let mut s = owner.state.lock_recover();
            if s.generation != generation {
                return;
            }
            s.controls_sync_scheduled = false;
            if !s.controls_pending {
                return;
            }
            if let Ok(Ok(permit)) = permit
                && let Some((guild, channel, _)) = s.target
            {
                permit.send(vec![Self::controls_command(&s, guild, channel)]);
                s.controls_pending = false;
            }
        });
    }
    pub(crate) fn dispatch(self: &Arc<Self>, kind: &str, d: &serde_json::Value) -> bool {
        self.dispatch_inner(kind, d, true)
    }
    /// Processes one gateway dispatch for the active call. Returns `true` when a
    /// moderator moved our active session to another voice channel in the same guild.
    fn dispatch_inner(self: &Arc<Self>, kind: &str, d: &serde_json::Value, connect: bool) -> bool {
        let mut s = self.state.lock_recover();
        let Some((guild, mut channel, user)) = s.target else {
            return false;
        };
        let mut moved_channel = false;
        match kind {
            "VOICE_STATE_UPDATE" if id(d, "user_id") == Some(user) => self.note(format!(
                "own VOICE_STATE_UPDATE: guild {}, channel {}, session {}",
                if id(d, "guild_id") == guild {
                    "matches"
                } else {
                    "differs"
                },
                if id(d, "channel_id") == Some(channel) {
                    "matches"
                } else {
                    "differs"
                },
                present(d, "session_id"),
            )),
            "VOICE_SERVER_UPDATE" => self.note(format!(
                "VOICE_SERVER_UPDATE: guild {}, channel {}, endpoint {}, token {}",
                if id(d, "guild_id") == guild {
                    "matches"
                } else {
                    "differs"
                },
                match d.get("channel_id") {
                    None | Some(serde_json::Value::Null) => "absent",
                    _ if id(d, "channel_id") == Some(channel) => "matches",
                    _ => "differs",
                },
                present(d, "endpoint"),
                present(d, "token"),
            )),
            "CALL_CREATE" | "CALL_UPDATE" | "CALL_DELETE"
                if id(d, "channel_id") == Some(channel) =>
            {
                // Only kind is allowlisted. Even field names can contain private data.
                self.note(format!("{kind} for the call channel"));
            }
            _ => {}
        }
        if matches!(
            kind,
            "STREAM_CREATE" | "STREAM_SERVER_UPDATE" | "STREAM_DELETE"
        ) {
            self.screen_event(&mut s, kind, d, connect);
            return false;
        }
        let has_session = s.session.is_some() || s.connecting || s.runtime.is_some();
        if kind == "CALL_DELETE" && guild.is_none() && id(d, "channel_id") == Some(channel) {
            if has_session {
                Self::clear(&mut s);
            } else if s.error.is_none() {
                if let Some(task) = s.task.take() {
                    task.abort();
                }
                s.session = None;
                s.server = None;
                let message = "Call could not be started";
                self.note(format!("join failed: {message}"));
                s.error = Some(message.into());
            }
            return false;
        }
        if kind == "VOICE_STATE_UPDATE"
            && id(d, "guild_id") == guild
            && id(d, "user_id") == Some(user)
        {
            let new_session = d["session_id"].as_str().filter(|value| !value.is_empty());
            let replaced_session = (s.connecting || s.runtime.is_some())
                && s.session
                    .as_ref()
                    .zip(new_session)
                    .is_some_and(|(active, new)| active.expose() != new);
            let event_channel = id(d, "channel_id");
            if replaced_session || event_channel.is_none() {
                if has_session {
                    Self::clear(&mut s);
                }
                return false;
            }
            if let Some(next_channel) = event_channel
                && next_channel != channel
            {
                if has_session && guild.is_some() {
                    // A moderator moved this same voice session to another channel in the
                    // guild. Follow the move instead of dropping locally and ghosting there.
                    channel = next_channel;
                    s.target = Some((guild, channel, user));
                    s.users.clear();
                    self.stop_screen_locked(&mut s, true, None);
                    self.stop_screen_locked(&mut s, false, None);
                    self.note("voice moved to another guild channel".into());
                    moved_channel = true;
                } else {
                    if has_session {
                        Self::clear(&mut s);
                    }
                    return false;
                }
            }
            // The first voice state can already name an audience member.
            // Subsequent updates still matter after the handshake has finished.
            let previous = s.server_audio;
            let was_deafened = s.output_blocked();
            let had_video = s.video_grant().is_some();
            s.server_audio.update(d);
            if had_video && s.video_grant().is_none() {
                self.revoke_video_locked(&mut s);
            }
            if previous != s.server_audio {
                Self::apply_audio_gates_locked(&mut s, was_deafened);
            }
        }
        if kind == "SPEAKING" {
            learn_ssrc(&mut s, guild, channel, d);
            return false;
        }
        if kind == "VOICE_STATE_UPDATE"
            && id(d, "guild_id") == guild
            && let Some(other) = id(d, "user_id").filter(|u| *u != user)
            && id(d, "channel_id") != Some(channel)
        {
            s.users.retain(|_, mapped| *mapped != other);
            if s.screen.watching(other) {
                self.stop_screen_viewer_locked(&mut s, other, None);
            }
        }
        if s.error.is_some() {
            return moved_channel;
        }
        if kind == "VOICE_SERVER_UPDATE"
            && (s.connecting || s.runtime.is_some())
            && id(d, "guild_id") == guild
            && (guild.is_some() || id(d, "channel_id") == Some(channel))
        {
            let endpoint = d
                .get("endpoint")
                .and_then(|v| v.as_str())
                .filter(|v| !v.is_empty());
            let token = d
                .get("token")
                .and_then(|v| v.as_str())
                .filter(|v| !v.is_empty());
            match (endpoint, token) {
                (None, _) if d.get("endpoint").is_some_and(serde_json::Value::is_null) => {
                    // Discord clears the endpoint briefly during server migration/region change.
                    if let Some(task) = s.task.take() {
                        task.abort();
                    }
                    if let Some(mut runtime) = s.runtime.take() {
                        runtime.shutdown();
                    }
                    s.connecting = false;
                    s.server = None;
                    s.region = None;
                    s.users.clear();
                    self.stop_screen_locked(&mut s, true, None);
                    self.stop_screen_locked(&mut s, false, None);
                    s.generation = s.generation.wrapping_add(1);
                    self.note("voice server paused for migration".into());
                    self.arm_handshake_timeout(&mut s);
                    return moved_channel;
                }
                (Some(endpoint), Some(token)) => {
                    if s.server.as_ref().is_some_and(|(old_ep, old_tok)| {
                        old_ep == endpoint && old_tok.expose() == token
                    }) {
                        return moved_channel;
                    }
                    if let Some(task) = s.task.take() {
                        task.abort();
                    }
                    if let Some(mut runtime) = s.runtime.take() {
                        runtime.shutdown();
                    }
                    s.connecting = false;
                    s.users.clear();
                    self.stop_screen_locked(&mut s, true, None);
                    self.stop_screen_locked(&mut s, false, None);
                    s.generation = s.generation.wrapping_add(1);
                    s.region = pc_voice::voice_region(endpoint);
                    s.server = Some((endpoint.to_owned(), pc_voice::Secret::new(token)));
                    self.note("voice server migrated".into());
                }
                _ => return moved_channel,
            }
        } else if s.connecting || s.runtime.is_some() {
            return moved_channel;
        } else {
            match kind {
                "VOICE_STATE_UPDATE"
                    if id(d, "guild_id") == guild
                        && id(d, "user_id") == Some(user)
                        && id(d, "channel_id") == Some(channel) =>
                {
                    if let Some(session) = d
                        .get("session_id")
                        .and_then(|v| v.as_str())
                        .filter(|v| !v.is_empty())
                    {
                        s.session = Some(pc_voice::Secret::new(session));
                    }
                }
                "VOICE_SERVER_UPDATE"
                    if id(d, "guild_id") == guild
                        && (guild.is_some() || id(d, "channel_id") == Some(channel)) =>
                {
                    if let (Some(endpoint), Some(token)) = (
                        d.get("endpoint")
                            .and_then(|v| v.as_str())
                            .filter(|v| !v.is_empty()),
                        d.get("token")
                            .and_then(|v| v.as_str())
                            .filter(|v| !v.is_empty()),
                    ) {
                        s.region = pc_voice::voice_region(endpoint);
                        s.server = Some((endpoint.to_owned(), pc_voice::Secret::new(token)));
                    }
                }
                _ => return moved_channel,
            }
        }
        let (Some(session), Some((endpoint, token))) = (s.session.clone(), s.server.clone()) else {
            return moved_channel;
        };
        s.connecting = true;
        if !connect {
            return moved_channel;
        }
        if let Some(task) = s.task.take() {
            task.abort();
        }
        self.note(format!(
            "voice connect started ({})",
            pc_voice::driver::voice_endpoint_shape(&endpoint)
        ));
        let generation = s.generation;
        let hevc_receive = s.hevc_receive;
        let coordinator = Arc::downgrade(self);
        s.task = Some(rt().spawn(async move {
            let result = tokio::time::timeout(
                std::time::Duration::from_secs(20),
                VoiceRuntime::connect_diagnosed(ConnectionInfo {
                    // A direct-message call identifies its voice server by the channel id.
                    guild: guild.unwrap_or(channel),
                    channel,
                    user,
                    session,
                    endpoint,
                    token,
                    hevc_receive,
                }),
            )
            .await;
            let mut status = {
                let Some(owner) = coordinator.upgrade() else {
                    return;
                };
                let mut s = owner.state.lock_recover();
                if s.generation != generation {
                    return;
                }
                s.connecting = false;
                let mut runtime = match result {
                    Ok(Ok(runtime)) => runtime,
                    failed => {
                        s.error = Some("Voice connection failed".into());
                        owner.note(match failed {
                            Ok(Err((_, detail))) => format!("voice connect failed: {detail}"),
                            _ => "voice connect failed: timed out after 20 s".into(),
                        });
                        return;
                    }
                };
                runtime.mute(s.input_blocked());
                let status = runtime.subscribe_status();
                s.runtime = Some(runtime);
                owner.note("voice connect succeeded".into());
                status
            };
            while !matches!(
                *status.borrow_and_update(),
                Status::Disconnected | Status::Failed
            ) {
                if status.changed().await.is_err() {
                    return;
                }
            }
            let Some(owner) = coordinator.upgrade() else {
                return;
            };
            let mut s = owner.state.lock_recover();
            if s.generation == generation {
                owner.stop_screen_locked(&mut s, true, None);
                owner.stop_screen_locked(&mut s, false, None);
            }
        }));
        moved_channel
    }
    pub(super) fn microphone_states(&self, guild: u64, channel: u64) -> HashMap<u64, bool> {
        let state = self.state.lock_recover();
        if let Some((active_guild, active_channel, _)) = state.target
            && active_guild.unwrap_or(0) == guild
            && active_channel == channel
            && let Some(runtime) = &state.runtime
        {
            return runtime.microphone_states();
        }
        HashMap::new()
    }
    fn snapshot(&self) -> VoiceSnapshot {
        let mut s = self.state.lock_recover();
        let screen = s.screen.snapshot(s.error.is_none() && s.voice_ready());
        if screen.ready
            && s.screen.first_ready(screen.publish_serial)
            && let Some(diag) = &self.session_diagnostics
        {
            diag.record("go_live", "media_ready");
        }
        VoiceSnapshot {
            generation: s.generation,
            guild: s.target.and_then(|t| t.0),
            channel: s.target.map(|t| t.1),
            phase: if s.error.is_some() {
                "failed"
            } else if let Some(runtime) = &s.runtime {
                match runtime.status() {
                    pc_voice::runtime::Status::Connected => "ready",
                    pc_voice::runtime::Status::Connecting => "connecting",
                    pc_voice::runtime::Status::Disconnected | pc_voice::runtime::Status::Failed => {
                        "failed"
                    }
                }
            } else if s.connecting {
                "connecting"
            } else if s.target.is_some() {
                "joining"
            } else {
                "idle"
            }
            .into(),
            muted: s.muted,
            deafened: s.deafened,
            access: s.access,
            video_grant: s.video_grant(),
            server_input_blocked: s.server_audio.input_blocked()
                || s.access == VoiceAccess::ListenOnly,
            server_output_blocked: s.server_audio.deafened,
            controls_pending: s.controls_pending,
            region: s.region.clone(),
            screen,
            connection: connection_info(&s),
            video: if let Some(runtime) = &s.runtime {
                let (ssrc, ready) = runtime.camera_status();
                VoiceVideoState {
                    ready,
                    ssrc,
                    sink_wants: None,
                }
            } else {
                #[cfg(test)]
                {
                    video_state(s.video)
                }
                #[cfg(not(test))]
                {
                    VoiceVideoState::default()
                }
            },
            error: s.error.clone().or_else(|| {
                s.runtime.as_ref().and_then(|r| {
                    if matches!(
                        r.status(),
                        pc_voice::runtime::Status::Disconnected | pc_voice::runtime::Status::Failed
                    ) {
                        Some("Voice connection lost".into())
                    } else {
                        None
                    }
                })
            }),
        }
    }
}
fn invalid(message: &str) -> CoreError {
    CoreError::InvalidState {
        message: message.into(),
    }
}
fn command(
    guild: Option<u64>,
    channel: Option<u64>,
    muted: bool,
    deafened: bool,
    self_stream: bool,
) -> pc_gateway::VoiceCommand {
    pc_gateway::VoiceCommand {
        guild_id: guild.and_then(NonZeroU64::new),
        channel_id: channel.and_then(NonZeroU64::new),
        self_mute: muted,
        self_deaf: deafened,
        self_stream,
        ..pc_gateway::VoiceCommand::default()
    }
}
/// Resolve the call a channel id names: the guild it belongs to, or `None` for a
/// direct-message channel. Anything else is unknown.
fn validate_channel(
    nav: &pc_store::NavigationSnapshot,
    guild: u64,
    channel: u64,
) -> Result<Option<u64>, CoreError> {
    if channel != 0
        && guild != 0
        && nav.guilds.iter().any(|g| g.id == guild)
        && nav
            .channels
            .iter()
            .any(|c| c.id == channel && c.guild_id == Some(guild) && matches!(c.kind, 2 | 13))
    {
        return Ok(Some(guild));
    }
    if channel != 0
        && nav
            .channels
            .iter()
            .any(|c| c.id == channel && c.guild_id.is_none() && matches!(c.kind, 1 | 3))
    {
        return Ok(None);
    }
    Err(invalid("Unknown guild voice channel"))
}
#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    /// Recheck immediately before the app opens an input or a picker.
    pub fn can_publish_video(&self, generation: u64, video_grant: u64) -> bool {
        let s = self.voice.state.lock_recover();
        generation == s.generation && s.error.is_none() && s.video_grant() == Some(video_grant)
    }

    pub fn voice_access(&self, guild: u64, channel: u64) -> VoiceAccess {
        let nav = self.navigation.snapshot();
        let (Some(user), Ok(guild)) = (nav.user_id, validate_channel(&nav, guild, channel)) else {
            return VoiceAccess::Unknown;
        };
        access::VoicePermissions::resolve(&self.account, guild, channel, user).audio
    }

    pub fn join_voice(&self, guild: u64, channel: u64) -> Result<(), CoreError> {
        self.join_voice_with_access(guild, channel, VoiceAccess::Allowed)
    }

    pub fn join_voice_with_access(
        &self,
        guild: u64,
        channel: u64,
        limit: VoiceAccess,
    ) -> Result<(), CoreError> {
        let lifecycle = self.lifecycle.lock_recover();
        let session = lifecycle
            .session
            .as_ref()
            .ok_or_else(|| invalid("Gateway is not running"))?;
        let nav = self.navigation.snapshot();
        let user = nav
            .user_id
            .filter(|u| *u != 0)
            .ok_or_else(|| invalid("Account is not ready"))?;
        let guild = validate_channel(&nav, guild, channel)?;
        if !self
            .gateway_ready
            .load(std::sync::atomic::Ordering::Acquire)
        {
            return Err(invalid("Gateway is not ready"));
        }
        let permit = session
            .voice_commands
            .try_reserve()
            .map_err(|_| invalid("Voice command queue unavailable"))?;
        let mut state = self.voice.state.lock_recover();
        let permissions = access::VoicePermissions::resolve(&self.account, guild, channel, user);
        let access = permissions.audio.restricted_by(limit);
        if !access.can_join() {
            return Err(invalid("Voice channel access unavailable"));
        }
        let mut batch: Vec<_> = state.screen.stops().collect();
        // A call is active when it names a channel; a direct-message call has no guild.
        if let Some((old_guild, _, _)) =
            state.target.filter(|(old_guild, _, _)| *old_guild != guild)
        {
            batch.push(command(old_guild, None, state.muted, state.deafened, false));
        }
        self.voice.join_locked(&mut state, guild, channel, user);
        state.access = access;
        state.video_permitted = permissions.video;
        state.video_commands = Some(session.voice_commands.downgrade());
        // A call starts with no screen share, whatever the previous one was doing.
        // Direct-message joins also request Call Connect (op 13) right before op 4.
        batch.push(pc_gateway::VoiceCommand {
            self_video: Some(false),
            call_connect: guild.is_none(),
            ..command(
                guild,
                Some(channel),
                state.announced_mute(),
                state.deafened,
                false,
            )
        });
        // Stage listeners wait for an explicit speaker state.
        state.server_audio.suppressed = permissions.stage
            || nav
                .channels
                .iter()
                .any(|c| c.id == channel && c.guild_id == guild && c.kind == 13);
        permit.send(batch);
        self.diagnostics
            .record_event(crate::diagnostics::DiagEvent {
                rel_ms: 0,
                phase: "voice",
                attempt: None,
                transport: "",
                status: None,
                close: "",
                queue_len: session.voice_commands.max_capacity()
                    - session.voice_commands.capacity(),
                outcome: "join_queued",
            });
        drop(state);
        self.voice.note(format!(
            "join: voice state update queued for a {} call",
            if guild.is_some() {
                "guild"
            } else {
                "direct-message"
            }
        ));
        Ok(())
    }
    pub async fn leave_voice(&self) -> Result<(), CoreError> {
        let (sender, generation, batch) = {
            let lifecycle = self.lifecycle.lock_recover();
            let mut state = self.voice.state.lock_recover();
            let mut batch: Vec<_> = state.screen.stops().collect();
            if let Some((guild, _, _)) = state.target {
                batch.push(command(guild, None, state.muted, state.deafened, false));
            }
            let Some(session) = &lifecycle.session else {
                VoiceCoordinator::clear(&mut state);
                return Ok(());
            };
            if batch.is_empty() {
                VoiceCoordinator::clear(&mut state);
                return Ok(());
            }
            // If the main gateway is transiently disconnected (e.g. OP 7 reconnect / resume),
            // defer the leave so ProjectionReady flushes it immediately after RESUMED.
            if !self
                .gateway_ready
                .load(std::sync::atomic::Ordering::Acquire)
            {
                VoiceCoordinator::clear(&mut state);
                state.pending_leave = Some(batch);
                return Ok(());
            }
            // Fast path: enqueue synchronously under the lock so concurrent `shutdown()`
            // cannot observe an already-cleared target while this task is suspended.
            match session.voice_commands.try_send(batch) {
                Ok(()) => {
                    VoiceCoordinator::clear(&mut state);
                    return Ok(());
                }
                Err(tokio::sync::mpsc::error::TrySendError::Closed(_)) => {
                    VoiceCoordinator::clear(&mut state);
                    return Err(invalid("Voice command queue unavailable"));
                }
                Err(tokio::sync::mpsc::error::TrySendError::Full(batch)) => {
                    // Never keep capture alive while waiting for queue capacity, even if
                    // the caller cancels this future during the wait.
                    VoiceCoordinator::clear(&mut state);
                    (session.voice_commands.clone(), state.generation, batch)
                }
            }
        };
        let permit = tokio::time::timeout(std::time::Duration::from_secs(5), sender.reserve())
            .await
            .map_err(|_| invalid("Voice command queue unavailable"))?
            .map_err(|_| invalid("Voice command queue unavailable"))?;
        let lifecycle = self.lifecycle.lock_recover();
        let state = self.voice.state.lock_recover();
        if state.generation == generation
            && (lifecycle.closed
                || lifecycle
                    .session
                    .as_ref()
                    .is_some_and(|session| session.voice_commands.same_channel(&sender)))
        {
            permit.send(batch);
        }
        Ok(())
    }
    /// Record whether this Mac can hardware-decode HEVC (Swift asks
    /// VideoToolbox). Legs connected afterwards offer receive-only H.265 in
    /// SelectProtocol; the current leg, if any, is unaffected.
    pub fn set_voice_hevc_receive(&self, enabled: bool) {
        self.voice.state.lock_recover().hevc_receive = enabled;
    }
    /// Applies the control flags locally first, then tries to signal them.
    /// A full or closed command queue (or a stopped gateway) therefore can
    /// never leave the microphone live: the local gate closes under the
    /// state lock and only the synchronisation is deferred. The returned
    /// error then means "applied locally, signalling pending", never
    /// "not applied" — callers must not read it as permission to unmute.
    pub fn set_voice_controls(&self, muted: bool, deafened: bool) -> Result<(), CoreError> {
        let sender = {
            let lifecycle = self.lifecycle.lock_recover();
            lifecycle
                .session
                .as_ref()
                .map(|session| session.voice_commands.clone())
        };
        let mut s = self.voice.state.lock_recover();
        VoiceCoordinator::apply_controls_locked(&mut s, muted, deafened);
        s.controls_pending = s.target.is_some();
        if !s.controls_pending {
            return Ok(());
        }
        if let Some(sender) = sender {
            if VoiceCoordinator::try_flush_controls_locked(&mut s, &sender) {
                return Ok(());
            }
            self.voice.schedule_controls_sync(&mut s, sender);
        }
        Err(invalid(
            "Voice controls applied locally; synchronisation is pending",
        ))
    }
    /// Tell Discord whether the screen is being shared. The flag rides the same
    /// voice state update as the mute flags, so it is sent only while a call is
    /// active and is carried forward by every later mute change.
    pub fn set_self_stream(&self, self_stream: bool) -> Result<(), CoreError> {
        let lifecycle = self.lifecycle.lock_recover();
        let session = lifecycle
            .session
            .as_ref()
            .ok_or_else(|| invalid("Gateway is not running"))?;
        let mut s = self.voice.state.lock_recover();
        if self_stream && s.video_grant().is_none() {
            return Err(invalid("Video permission unavailable"));
        }
        if let Some((guild, channel, _)) = s.target {
            session
                .voice_commands
                .try_send(vec![pc_gateway::VoiceCommand {
                    self_video: s.camera_announced,
                    ..command(
                        guild,
                        Some(channel),
                        s.announced_mute(),
                        s.deafened,
                        self_stream || s.screen.advertised(),
                    )
                }])
                .map_err(|_| invalid("Voice command queue unavailable"))?;
            // This update carried the full current control flags too.
            s.controls_pending = false;
        }
        s.streaming = self_stream;
        Ok(())
    }
    pub fn start_voice_screen(
        &self,
        generation: u64,
        watch_user: Option<u64>,
        video_grant: Option<u64>,
    ) -> Result<(), CoreError> {
        let lifecycle = self.lifecycle.lock_recover();
        let session = lifecycle
            .session
            .as_ref()
            .ok_or_else(|| invalid("Gateway is not running"))?;
        if !self
            .gateway_ready
            .load(std::sync::atomic::Ordering::Acquire)
        {
            return Err(invalid("Gateway is not ready"));
        }
        self.voice
            .begin_screen(
                generation,
                watch_user,
                video_grant,
                &session.voice_commands,
                &self.account,
            )
            .inspect_err(|_| self.diagnostics.record("go_live", "start_rejected"))
    }

    /// Sets what the next Go Live stream announces. Call before `start_voice_screen`; a
    /// stream already connecting keeps the quality it started with.
    pub fn set_voice_screen_quality(&self, quality: VoiceScreenQuality) -> Result<(), CoreError> {
        let validated = quality
            .validated()
            .ok_or_else(|| invalid("Unsupported screen share quality"))?;
        self.voice.state.lock_recover().screen.quality = Some(validated);
        Ok(())
    }

    pub fn stop_voice_screen(&self, generation: u64, watching: bool) -> Result<(), CoreError> {
        let mut s = self.voice.state.lock_recover();
        if generation != s.generation {
            return Ok(());
        }
        self.voice.stop_screen_locked(&mut s, !watching, None);
        self.diagnostics.record("go_live", "stopped_locally");
        Ok(())
    }

    /// Stops watching a single Go Live stream without affecting other active viewers.
    pub fn stop_voice_screen_watch(&self, generation: u64, user_id: u64) -> Result<(), CoreError> {
        let mut s = self.voice.state.lock_recover();
        if generation != s.generation {
            return Ok(());
        }
        self.voice.stop_screen_viewer_locked(&mut s, user_id, None);
        self.diagnostics.record("go_live", "stopped_locally");
        Ok(())
    }

    pub fn submit_voice_screen_frame(
        &self,
        generation: u64,
        publish_serial: u64,
        frame: Vec<u8>,
    ) -> Result<u32, CoreError> {
        let mut s = self.voice.state.lock_recover();
        if generation != s.generation || s.error.is_some() {
            return Err(invalid("Voice session is inactive"));
        }
        if s.video_grant().is_none() {
            return Err(invalid("Video permission unavailable"));
        }
        if !s.voice_ready() {
            return Ok(0);
        }
        s.screen.send(publish_serial, &frame)
    }

    /// The encoder instructions for the camera, or with `publish_serial` for that screen
    /// publication. `None` while there is no video source to control. Reading clears a
    /// pending keyframe request.
    pub fn voice_video_control(
        &self,
        generation: u64,
        publish_serial: Option<u64>,
    ) -> Option<VoiceVideoControl> {
        let mut s = self.voice.state.lock_recover();
        if generation != s.generation || s.error.is_some() {
            return None;
        }
        match publish_serial {
            Some(serial) => s.screen.video_control(serial),
            None => s.runtime.as_mut().and_then(VoiceRuntime::video_control),
        }
        .map(VoiceVideoControl::from)
    }

    /// Ask `user_id` for a new keyframe of their camera, or of the watched screen. For a
    /// decoder that cannot continue; rate-limited, so it can be called per failed frame.
    pub fn request_voice_video_keyframe(&self, generation: u64, user_id: u64, screen: bool) {
        let mut s = self.voice.state.lock_recover();
        if generation != s.generation || s.error.is_some() {
            return;
        }
        if screen {
            s.screen.request_keyframe(user_id);
        } else if let Some(runtime) = &mut s.runtime {
            runtime.request_keyframe(user_id);
        }
    }

    pub fn receive_voice_screen_frames(&self, generation: u64) -> Vec<VoiceVideoFrame> {
        let mut s = self.voice.state.lock_recover();
        if generation != s.generation || !s.voice_ready() {
            return Vec::new();
        }
        s.screen
            .drain()
            .into_iter()
            .map(|frame| VoiceVideoFrame {
                generation,
                user_id: frame.user,
                timestamp: frame.timestamp,
                codec: frame.codec.name().to_owned(),
                data: frame.data,
            })
            .collect()
    }

    /// Submit one 20 ms frame of 48 kHz interleaved stereo system audio.
    pub fn submit_voice_screen_pcm(
        &self,
        generation: u64,
        publish_serial: u64,
        audio_epoch: u64,
        samples: Vec<i16>,
    ) -> Result<(), CoreError> {
        if samples.len() != pc_voice::runtime::PCM_SAMPLES_PER_FRAME {
            return Err(invalid("Expected 1920 interleaved PCM samples"));
        }
        let s = self
            .voice
            .state
            .try_lock()
            .map_err(|_| invalid("Voice session is busy"))?;
        if generation != s.generation || s.error.is_some() {
            return Err(invalid("Voice session is inactive"));
        }
        if s.video_grant().is_none() {
            return Err(invalid("Video permission unavailable"));
        }
        if !s.voice_ready() {
            return Err(invalid("Voice session is not ready"));
        }
        s.screen.send_pcm(publish_serial, audio_epoch, &samples)
    }

    /// Poll the current stream owner's audio. Returns up to four 20 ms frames
    /// of interleaved stereo PCM at 48 kHz, or an empty buffer if unavailable.
    pub fn receive_voice_screen_pcm(&self, generation: u64, watch_serial: u64) -> Vec<i16> {
        let Ok(mut s) = self.voice.state.try_lock() else {
            return Vec::new();
        };
        if generation != s.generation || s.output_blocked() || s.error.is_some() || !s.voice_ready()
        {
            return Vec::new();
        }
        s.screen.receive_pcm(watch_serial)
    }

    /// Block until the watched stream's owner produces PCM or `timeout_ms`
    /// elapses, whichever comes first. Wakes on the runtime's playout-tick
    /// activity signal, so an empty result costs one wait inside the core
    /// instead of a poll loop in Swift. Empty when the call cannot deliver
    /// audio, matching `receive_voice_screen_pcm`.
    pub async fn receive_voice_screen_pcm_wait(
        &self,
        generation: u64,
        watch_serial: u64,
        timeout_ms: u64,
    ) -> Vec<i16> {
        let deadline = std::time::Instant::now() + std::time::Duration::from_millis(timeout_ms);
        loop {
            let (deliverable, notify) = {
                let mut s = self.voice.state.lock_recover();
                let deliverable = generation == s.generation
                    && !s.output_blocked()
                    && s.error.is_none()
                    && s.voice_ready();
                let notify = if deliverable {
                    s.screen.pcm_activity(watch_serial)
                } else {
                    None
                };
                (deliverable, notify)
            };
            if !deliverable {
                // Nothing can wake this wait, and returning empty at once
                // would send Swift straight back into a busy loop. Ride out
                // the deadline on a short cadence, rechecking readiness in
                // case the call becomes deliverable during the wait.
                let remaining = deadline.saturating_duration_since(std::time::Instant::now());
                if remaining.is_zero() {
                    return Vec::new();
                }
                tokio::time::sleep(remaining.min(std::time::Duration::from_millis(20))).await;
                continue;
            }
            let Some(notify) = notify else {
                // The viewer is not connected yet, so nothing can wake this
                // wait. Retry on a short cadence instead of returning empty
                // into a busy loop.
                let remaining = deadline.saturating_duration_since(std::time::Instant::now());
                if remaining.is_zero() {
                    return Vec::new();
                }
                tokio::time::sleep(remaining.min(std::time::Duration::from_millis(20))).await;
                continue;
            };
            // Register before draining so a tick queued in between cannot be
            // missed: the enabled future is woken even if the drain is empty.
            let notified = notify.notified();
            tokio::pin!(notified);
            notified.as_mut().enable();
            let samples = {
                let mut s = self.voice.state.lock_recover();
                if generation != s.generation
                    || s.output_blocked()
                    || s.error.is_some()
                    || !s.voice_ready()
                {
                    Vec::new()
                } else {
                    s.screen.receive_pcm(watch_serial)
                }
            };
            if !samples.is_empty() {
                return samples;
            }
            let remaining = deadline.saturating_duration_since(std::time::Instant::now());
            if remaining.is_zero() {
                return Vec::new();
            }
            let _ = tokio::time::timeout(remaining, &mut notified).await;
        }
    }

    pub fn voice_snapshot(&self) -> VoiceSnapshot {
        self.voice.snapshot()
    }
    /// Handshake milestones since the last call, oldest first, for the app log. They hold
    /// no token, session id or endpoint.
    pub fn take_voice_diagnostics(&self) -> Vec<String> {
        self.voice.take_diagnostics()
    }
    pub fn submit_voice_pcm(&self, generation: u64, samples: Vec<i16>) -> Result<(), CoreError> {
        self.submit_voice_input(generation, samples, false)
    }

    pub fn submit_voice_input(
        &self,
        generation: u64,
        samples: Vec<i16>,
        focused_push_to_talk: bool,
    ) -> Result<(), CoreError> {
        if samples.len() != 1920 {
            return Err(invalid("Expected 1920 interleaved PCM samples"));
        }
        let s = self.voice.state.lock_recover();
        if generation != s.generation
            || s.input_blocked()
            || !s.access.can_join()
            || (s.access == VoiceAccess::PushToTalk && !focused_push_to_talk)
        {
            return Err(invalid("Voice session is inactive or muted"));
        }
        s.runtime
            .as_ref()
            .ok_or_else(|| invalid("Voice session is not ready"))?
            .send_pcm(&samples)
            .map_err(|_| invalid("Voice audio queue unavailable"))
    }
    /// Announce the camera on the voice WebSocket, scoped to this call generation.
    ///
    /// Turning the camera off stops the local sender first and records the
    /// new announced flag for this generation only; if the command queue has
    /// no room, that stop stays pending (shared with the controls sync) and
    /// is reported as an error instead of a false success. Turning it on
    /// requires both queue room and a ready camera transport, and a failed
    /// start leaves the announced flag untouched.
    pub fn set_voice_camera(
        &self,
        generation: u64,
        video_grant: u64,
        enabled: bool,
    ) -> Result<(), CoreError> {
        let sender = {
            let lifecycle = self.lifecycle.lock_recover();
            lifecycle
                .session
                .as_ref()
                .map(|session| session.voice_commands.clone())
        };
        let mut s = self.voice.state.lock_recover();
        let target = s
            .target
            .filter(|_| generation == s.generation && s.error.is_none());
        let Some((guild, channel, _)) = target else {
            return if enabled {
                Err(invalid("Voice session is inactive"))
            } else {
                Ok(())
            };
        };
        if s.video_grant() != Some(video_grant) {
            return if enabled {
                Err(invalid("Video permission unavailable"))
            } else {
                Ok(())
            };
        }
        if enabled {
            let Some(sender) = sender else {
                return Err(invalid("Gateway is not running"));
            };
            let permit = sender
                .try_reserve()
                .map_err(|_| invalid("Voice command queue unavailable"))?;
            let announced = s
                .runtime
                .as_ref()
                .is_some_and(|runtime| runtime.set_camera(true));
            if !announced {
                return Err(invalid("Camera signalling is not ready"));
            }
            s.camera_announced = Some(true);
            permit.send(vec![VoiceCoordinator::controls_command(&s, guild, channel)]);
            s.controls_pending = false;
            return Ok(());
        }
        // Local stop first: late frames from the old source find no sender.
        let _ = s
            .runtime
            .as_ref()
            .is_some_and(|runtime| runtime.set_camera(false));
        s.camera_announced = Some(false);
        let Some(sender) = sender else {
            s.controls_pending = true;
            return Err(invalid(
                "Camera stopped locally; synchronisation is pending",
            ));
        };
        let reserved = sender.try_reserve();
        match reserved {
            Ok(permit) => {
                permit.send(vec![VoiceCoordinator::controls_command(&s, guild, channel)]);
                s.controls_pending = false;
                Ok(())
            }
            Err(_) => {
                s.controls_pending = true;
                self.voice.schedule_controls_sync(&mut s, sender.clone());
                Err(invalid(
                    "Camera stopped locally; synchronisation is pending",
                ))
            }
        }
    }

    /// Encrypt one H.264 access unit with DAVE and send its RTP packets.
    pub async fn submit_voice_video_frame(
        &self,
        generation: u64,
        video_grant: u64,
        frame: Vec<u8>,
    ) -> Result<u32, CoreError> {
        #[cfg(test)]
        let transport;
        {
            let mut s = self.voice.state.lock_recover();
            if generation != s.generation || s.target.is_none() || s.error.is_some() {
                return Err(invalid("Voice session is inactive"));
            }
            if s.video_grant() != Some(video_grant) {
                return Err(invalid("Video permission unavailable"));
            }
            if let Some(runtime) = &mut s.runtime {
                return runtime
                    .send_camera(&frame)
                    .map_err(|error| invalid(&format!("Video frame was not sent: {error}")));
            }
            #[cfg(test)]
            {
                if !s.video.is_some_and(|video| video.is_sendable()) {
                    return Err(invalid("Video signalling is not ready"));
                }
                transport = s
                    .video_transport
                    .clone()
                    .ok_or_else(|| invalid("Video transport is not ready"))?;
            }
            #[cfg(not(test))]
            return Err(invalid("Video transport is not ready"));
        }
        #[cfg(test)]
        transport
            .lock()
            .await
            .send(&frame)
            .await
            .map(|count| count as u32)
            .map_err(|error| invalid(&format!("Video frame was not sent: {error:?}")))
    }
    pub async fn receive_voice_pcm(&self, generation: u64) -> Option<VoicePcmFrame> {
        loop {
            {
                let mut s = self.voice.state.lock_recover();
                if generation != s.generation || s.target.is_none() || s.error.is_some() {
                    return None;
                }
                if s.runtime.as_ref().is_some_and(|r| {
                    matches!(
                        r.status(),
                        pc_voice::runtime::Status::Disconnected | pc_voice::runtime::Status::Failed
                    )
                }) {
                    return None;
                }
                let deafened = s.output_blocked();
                if let Some(frame) = s.runtime.as_mut().and_then(|r| r.try_receive_pcm()) {
                    if !deafened {
                        return Some(VoicePcmFrame {
                            generation,
                            samples: frame.samples,
                        });
                    }
                    continue;
                }
            }
            tokio::time::sleep(std::time::Duration::from_millis(10)).await;
        }
    }
    /// Per-speaker audio for one playout tick. Empty when the call cannot deliver
    /// audio, matching the conditions under which `receive_voice_pcm` returns `None`.
    pub async fn receive_voice_pcm_per_user(&self, generation: u64) -> Vec<VoiceUserPcmFrame> {
        loop {
            let activity = self
                .voice
                .state
                .lock_recover()
                .runtime
                .as_ref()
                .map(|runtime| runtime.pcm_activity());
            // Register before draining, so a tick queued in between still wakes this wait.
            let queued = activity.as_ref().map(|activity| activity.notified());
            tokio::pin!(queued);
            if let Some(queued) = queued.as_mut().as_pin_mut() {
                queued.enable();
            }
            {
                let mut s = self.voice.state.lock_recover();
                if generation != s.generation || s.target.is_none() || s.error.is_some() {
                    return Vec::new();
                }
                if s.runtime.as_ref().is_some_and(|r| {
                    matches!(
                        r.status(),
                        pc_voice::runtime::Status::Disconnected | pc_voice::runtime::Status::Failed
                    )
                }) {
                    return Vec::new();
                }
                let deafened = s.output_blocked();
                let frames = s
                    .runtime
                    .as_mut()
                    .and_then(|r| r.try_receive_pcm_per_user());
                if let Some(frames) = frames {
                    if !deafened {
                        return map_user_frames(generation, frames);
                    }
                    continue;
                }
            }
            // The tick itself wakes the wait; the deadline only notices a call that ended.
            match queued.as_pin_mut() {
                Some(queued) => {
                    let recheck = std::time::Duration::from_millis(100);
                    let _ = tokio::time::timeout(recheck, queued).await;
                }
                None => tokio::time::sleep(std::time::Duration::from_millis(10)).await,
            }
        }
    }
    /// Drain DAVE-authenticated camera frames for the active call.
    pub fn receive_voice_video_frames(&self, generation: u64) -> Vec<VoiceVideoFrame> {
        let mut s = self.voice.state.lock_recover();
        if generation != s.generation || s.target.is_none() || s.error.is_some() {
            return Vec::new();
        }
        if let Some(runtime) = &mut s.runtime {
            return runtime
                .drain_camera()
                .into_iter()
                .map(|frame| VoiceVideoFrame {
                    generation,
                    user_id: frame.user,
                    timestamp: frame.timestamp,
                    codec: frame.codec.name().to_owned(),
                    data: frame.data,
                })
                .collect();
        }
        #[cfg(not(test))]
        return Vec::new();
        #[cfg(test)]
        {
            let codec = s
                .video_receive
                .as_ref()
                .map_or("H264", |receiver| receiver.codec().name())
                .to_owned();
            s.video_receive
                .as_mut()
                .map_or_else(Vec::new, VideoReceiver::drain)
                .into_iter()
                .filter_map(|frame| {
                    Some(VoiceVideoFrame {
                        generation,
                        user_id: *s.users.get(&frame.ssrc)?,
                        timestamp: frame.timestamp,
                        codec: codec.clone(),
                        data: frame.data,
                    })
                })
                .collect()
        }
    }

    /// Block until camera frames are available or `timeout_ms` elapses.
    /// Songbird's packet queue exposes no wakeup hook (and the driver is
    /// vendored), so the wait re-drains on a short cadence here instead of
    /// round-tripping through Swift every 33 ms. Empty when the call cannot
    /// deliver video, matching `receive_voice_video_frames`.
    pub async fn receive_voice_video_frames_wait(
        &self,
        generation: u64,
        timeout_ms: u64,
    ) -> Vec<VoiceVideoFrame> {
        let deadline = std::time::Instant::now() + std::time::Duration::from_millis(timeout_ms);
        loop {
            let frames = self.receive_voice_video_frames(generation);
            if !frames.is_empty() {
                return frames;
            }
            // Ride out the redrain cadence until the deadline whether or not
            // video is deliverable right now: returning empty at once would
            // send Swift straight back into a busy loop, and the call may
            // become deliverable during the wait.
            let remaining = deadline.saturating_duration_since(std::time::Instant::now());
            if remaining.is_zero() {
                return Vec::new();
            }
            // One redrain per 60 Hz frame keeps latency under a frame without
            // waking the runtime more often than frames can arrive.
            tokio::time::sleep(remaining.min(std::time::Duration::from_millis(16))).await;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    /// A client with a running session, one guild voice channel and one direct message.
    pub(super) fn client_with_session() -> (
        Arc<PaneClient>,
        tokio::sync::mpsc::Receiver<Vec<pc_gateway::VoiceCommand>>,
    ) {
        let client = PaneClient::new(
            crate::ClientConfig {
                locale: "en".into(),
                cache_dir: "".into(),
            },
            Arc::new(Http),
            Arc::new(Ws),
        );
        let mut nav = pc_store::NavigationSnapshot {
            user_id: Some(3),
            ..Default::default()
        };
        nav.guilds.push(pc_store::GuildSummary {
            id: 1,
            name: "g".into(),
        });
        nav.channels.push(pc_store::ChannelSummary {
            id: 2,
            guild_id: Some(1),
            name: "voice".into(),
            kind: 2,
        });
        nav.channels.push(pc_store::ChannelSummary {
            id: 7,
            guild_id: None,
            name: "dm".into(),
            kind: 1,
        });
        client.navigation.restore(nav);
        client
            .account
            .apply_ready(json!({"user":{"id":"3"},"guilds":[{
                "id":"1","owner_id":"9","roles":[{"id":"1","permissions":"36701696"}],
                "members":[{"user_id":"3","roles":[]}],
                "channels":[{"id":"2","type":2,"permission_overwrites":[]}]
            }]}))
            .unwrap();
        client
            .gateway_ready
            .store(true, std::sync::atomic::Ordering::Release);
        let (voice_commands, commands) = tokio::sync::mpsc::channel(16);
        let (stop, _stop_rx) = tokio::sync::watch::channel(false);
        client.lifecycle.lock_recover().session = Some(crate::SessionTask {
            stop,
            task: rt().spawn(async {}),
            voice_commands,
            presence_commands: crate::presence::SessionPresence::new(
                pc_gateway::presence_commands().0,
            ),
            member_requests: pc_gateway::member_requests().0,
        });
        (client, commands)
    }
    #[test]
    fn incomplete_or_denied_channel_never_queues_a_guild_join() {
        let (client, mut commands) = client_with_session();
        for permissions in ["0", "1024", "1048576"] {
            client
                .account
                .apply_ready(json!({"user":{"id":"3"},"guilds":[{
                    "id":"1","owner_id":"9","roles":[{"id":"1","permissions":permissions}],
                    "members":[{"user_id":"3","roles":[]}],
                    "channels":[{"id":"2","type":2,"permission_overwrites":[]}]
                }]}))
                .unwrap();
            assert!(client.join_voice(1, 2).is_err());
            assert!(commands.try_recv().is_err());
            assert!(client.voice_snapshot().channel.is_none());
        }
        client.account.restore(Default::default());
        assert!(client.join_voice(1, 2).is_err());
        assert!(commands.try_recv().is_err());
        client.join_voice(0, 7).unwrap();
        assert_eq!(commands.try_recv().unwrap().len(), 1);
    }
    #[test]
    fn stage_invitation_does_not_open_microphone_before_acceptance() {
        let (client, _commands) = client_with_session();
        let mut nav = client.navigation.snapshot();
        nav.channels.iter_mut().find(|c| c.id == 2).unwrap().kind = 13;
        client.navigation.restore(nav);
        client.join_voice(1, 2).unwrap();
        assert!(client.voice_snapshot().server_input_blocked);
        let update = |pending: serde_json::Value| {
            client.voice.dispatch(
                "VOICE_STATE_UPDATE",
                &json!({"guild_id":"1","user_id":"3","channel_id":"2","session_id":"local",
                    "suppress":false,"request_to_speak_timestamp":pending}),
            );
        };
        assert_eq!(client.voice_snapshot().video_grant, None);
        update(json!("2024-01-02T03:04:05.000Z"));
        assert!(client.voice_snapshot().server_input_blocked);
        assert_eq!(client.voice_snapshot().video_grant, None);
        update(json!(null));
        assert!(!client.voice_snapshot().server_input_blocked);
        assert_eq!(client.voice_snapshot().video_grant, Some(0));
        client.set_self_stream(true).unwrap();
        client.voice.dispatch("VOICE_STATE_UPDATE",
            &json!({"guild_id":"1","user_id":"3","channel_id":"2","session_id":"local","suppress":true}));
        assert_eq!(client.voice_snapshot().video_grant, None);
        assert!(!client.voice.state.lock_recover().streaming);
        update(json!(null));
        assert_eq!(client.voice_snapshot().video_grant, Some(1));
    }
    #[test]
    fn own_server_restrictions_close_pcm_independently_of_local_controls() {
        let (client, mut commands) = client_with_session();
        client.join_voice(1, 2).unwrap();
        let generation = client.voice_snapshot().generation;
        commands.try_recv().unwrap();
        let update = |partial: serde_json::Value| {
            let mut d = json!({"user_id":"3","guild_id":"1","channel_id":"2","session_id":"local"});
            d.as_object_mut()
                .unwrap()
                .extend(partial.as_object().unwrap().clone());
            client.voice.dispatch("VOICE_STATE_UPDATE", &d);
        };
        let assert_pcm = |expected: &str| {
            let result = client.submit_voice_pcm(generation, vec![1; 1920]);
            assert!(
                matches!(&result, Err(CoreError::InvalidState {message}) if message == expected),
                "{result:?}"
            );
        };
        let blocked = "Voice session is inactive or muted";
        let waiting = "Voice session is not ready";
        update(json!({"mute":true}));
        assert_pcm(blocked);
        // The live leg also processes updates after the handshake has started.
        client.voice.state.lock_recover().connecting = true;
        client.set_voice_controls(false, false).unwrap();
        let flags = commands.try_recv().unwrap();
        assert!(!flags[0].self_mute && !flags[0].self_deaf);
        assert_pcm(blocked);
        update(json!({"self_mute":false}));
        update(json!({"user_id":"7","mute":false}));
        update(json!({"guild_id":"9","mute":false}));
        assert_pcm(blocked);
        update(json!({"mute":false}));
        assert_pcm(waiting);
        update(json!({"suppress":true}));
        assert_pcm(blocked);
        let stage = client.voice_snapshot();
        assert!(stage.server_input_blocked && !stage.server_output_blocked);
        update(json!({"suppress":false,"deaf":true}));
        assert_pcm(blocked);
        let deaf = client.voice_snapshot();
        assert!(deaf.server_output_blocked && deaf.server_input_blocked);
        assert!(!deaf.muted && !deaf.deafened);
        client.set_voice_controls(true, false).unwrap();
        update(json!({"deaf":false}));
        assert_pcm(blocked);
        client.set_voice_controls(false, false).unwrap();
        assert_pcm(waiting);
        update(json!({"deaf":true}));
        client.join_voice(0, 7).unwrap();
        let next = client.voice_snapshot();
        assert!(!next.server_output_blocked && !next.server_input_blocked);
    }
    #[test]
    fn hevc_capability_survives_joining_a_call() {
        rt().block_on(async {
            let (client, _commands) = client_with_session();
            assert!(!client.voice.state.lock_recover().hevc_receive);
            client.set_voice_hevc_receive(true);
            client.join_voice(1, 2).unwrap();
            assert!(client.voice.state.lock_recover().hevc_receive);
            client.voice.reset();
            assert!(client.voice.state.lock_recover().hevc_receive);
            client.set_voice_hevc_receive(false);
            assert!(!client.voice.state.lock_recover().hevc_receive);
        });
    }
    #[test]
    fn joining_a_direct_message_channel_sends_a_command_without_a_guild() {
        rt().block_on(async {
            let (client, mut commands) = client_with_session();
            client.join_voice(0, 7).unwrap();
            let batch = commands.try_recv().unwrap();
            assert_eq!(batch.len(), 1);
            assert_eq!(batch[0].guild_id, None);
            assert_eq!(batch[0].channel_id, NonZeroU64::new(7));
            let snapshot = client.voice_snapshot();
            assert_eq!(snapshot.guild, None);
            assert_eq!(snapshot.channel, Some(7));
            // Moving to a guild channel leaves the direct-message call first.
            client.join_voice(1, 2).unwrap();
            let batch = commands.try_recv().unwrap();
            assert_eq!(batch.len(), 2);
            assert_eq!(batch[0].guild_id, None);
            assert_eq!(batch[0].channel_id, None);
            assert_eq!(batch[1].guild_id, NonZeroU64::new(1));
            assert_eq!(batch[1].channel_id, NonZeroU64::new(2));
            client.voice.reset();
        });
    }
    #[test]
    fn leaving_a_direct_message_call_sends_a_command_without_a_guild() {
        rt().block_on(async {
            let (client, mut commands) = client_with_session();
            client.join_voice(0, 7).unwrap();
            commands.try_recv().unwrap();
            client.leave_voice().await.unwrap();
            let batch = commands.try_recv().unwrap();
            assert_eq!(batch.len(), 1);
            assert_eq!(batch[0].guild_id, None);
            assert_eq!(batch[0].channel_id, None);
            assert_eq!(client.voice_snapshot().phase, "idle");
            client.voice.reset();
        });
    }
    #[test]
    fn the_stream_flag_rides_the_voice_state_update_and_survives_a_mute_change() {
        rt().block_on(async {
            let (client, mut commands) = client_with_session();
            client.join_voice(1, 2).unwrap();
            commands.try_recv().unwrap();
            client.set_self_stream(true).unwrap();
            let batch = commands.try_recv().unwrap();
            assert_eq!(batch.len(), 1);
            assert!(batch[0].self_stream);
            assert!(!batch[0].self_mute);
            // A mute change carries the screen flag forward instead of clearing it.
            client.set_voice_controls(true, false).unwrap();
            let batch = commands.try_recv().unwrap();
            assert!(batch[0].self_mute);
            assert!(batch[0].self_stream);
            client.set_self_stream(false).unwrap();
            let batch = commands.try_recv().unwrap();
            assert!(!batch[0].self_stream);
            client.voice.reset();
        });
    }
    #[test]
    fn local_mute_applies_at_a_full_queue_and_syncs_only_the_newest_flags() {
        rt().block_on(async {
            let (client, mut commands) = client_with_session();
            client.join_voice(1, 2).unwrap();
            commands.try_recv().unwrap();
            let generation = client.voice_snapshot().generation;
            for _ in 0..16 {
                client
                    .lifecycle
                    .lock_recover()
                    .session
                    .as_ref()
                    .unwrap()
                    .voice_commands
                    .try_send(vec![pc_gateway::VoiceCommand::default()])
                    .unwrap();
            }
            // A full queue must not leave the microphone live.
            let error = client.set_voice_controls(true, false).unwrap_err();
            assert!(
                matches!(&error, CoreError::InvalidState { message } if message.contains("pending")),
                "{error:?}"
            );
            assert!(client.voice_snapshot().muted);
            assert!(client.voice_snapshot().controls_pending);
            for _ in 0..10 {
                assert!(client
                    .submit_voice_pcm(generation, vec![1; 1920])
                    .is_err());
            }
            // Rapid toggles while still full coalesce to the newest flags.
            assert!(client.set_voice_controls(false, false).is_err());
            assert!(client.set_voice_controls(true, true).is_err());
            let snapshot = client.voice_snapshot();
            assert!(snapshot.muted && snapshot.deafened);
            assert!(client
                .submit_voice_pcm(generation, vec![1; 1920])
                .is_err());

            // Once room frees, exactly one update arrives, with the newest flags.
            let mut batches = Vec::new();
            while batches.len() < 17 {
                match tokio::time::timeout(std::time::Duration::from_secs(2), commands.recv()).await
                {
                    Ok(Some(batch)) => batches.push(batch),
                    _ => break,
                }
            }
            let controls: Vec<_> = batches
                .iter()
                .flatten()
                .filter(|command| command.channel_id.is_some())
                .collect();
            assert_eq!(controls.len(), 1, "{batches:?}");
            assert!(controls[0].self_mute && controls[0].self_deaf);
            assert!(!client.voice_snapshot().controls_pending);
            assert!(
                tokio::time::timeout(std::time::Duration::from_millis(100), commands.recv())
                    .await
                    .is_err(),
                "no intermediate toggle is replayed"
            );
            client.voice.reset();
        });
    }
    #[test]
    fn local_mute_applies_at_a_closed_queue_and_a_channel_change_drops_the_pending_sync() {
        rt().block_on(async {
            let (client, mut commands) = client_with_session();
            client.join_voice(1, 2).unwrap();
            commands.try_recv().unwrap();
            let generation = client.voice_snapshot().generation;
            // Close the queue: the local gate still closes.
            drop(commands);
            assert!(client.set_voice_controls(true, false).is_err());
            assert!(client.voice_snapshot().muted);
            assert!(client.submit_voice_pcm(generation, vec![1; 1920]).is_err());
            assert!(client.voice.state.lock_recover().controls_pending);
            // A channel change starts a new generation; the pending sync of
            // the old one must not be sent into the new call.
            client.voice.join(Some(1), 9, 3);
            assert!(!client.voice.state.lock_recover().controls_pending);
            assert!(
                client.voice_snapshot().muted,
                "flags carry into the new call"
            );
        });
    }
    #[test]
    fn camera_stop_at_a_full_queue_is_local_first_and_start_stays_unsignalled() {
        rt().block_on(async {
            let (client, mut commands) = client_with_session();
            client.join_voice(1, 2).unwrap();
            commands.try_recv().unwrap();
            let generation = client.voice_snapshot().generation;
            let sender = client
                .lifecycle
                .lock_recover()
                .session
                .as_ref()
                .unwrap()
                .voice_commands
                .clone();
            // Start with room but no camera transport: refused, flag untouched.
            let error = client.set_voice_camera(generation, 0, true).unwrap_err();
            assert!(
                matches!(&error, CoreError::InvalidState { message } if message.contains("not ready")),
                "{error:?}"
            );
            assert_eq!(client.voice.state.lock_recover().camera_announced, None);
            // Fill the queue, then stop: local flag drops first, signalling pends.
            for _ in 0..16 {
                sender
                    .try_send(vec![pc_gateway::VoiceCommand::default()])
                    .unwrap();
            }
            let error = client.set_voice_camera(generation, 0, false).unwrap_err();
            assert!(
                matches!(&error, CoreError::InvalidState { message } if message.contains("pending")),
                "{error:?}"
            );
            assert_eq!(
                client.voice.state.lock_recover().camera_announced,
                Some(false),
                "the local stop is recorded for this generation"
            );
            // A start at the same full queue must not announce or take the flag.
            assert!(client.set_voice_camera(generation, 0, true).is_err());
            assert_eq!(client.voice.state.lock_recover().camera_announced, Some(false));
            // A stale generation can stop silently but never start.
            assert!(client.set_voice_camera(generation + 1, 0, false).is_ok());
            assert!(client.set_voice_camera(generation + 1, 0, true).is_err());
            client.voice.reset();
        });
    }
    #[tokio::test(start_paused = true)]
    async fn leave_at_a_full_queue_times_out_and_ends_the_local_generation() {
        let (client, mut commands) = client_with_session();
        client.join_voice(1, 2).unwrap();
        commands.try_recv().unwrap();
        let sender = client
            .lifecycle
            .lock_recover()
            .session
            .as_ref()
            .unwrap()
            .voice_commands
            .clone();
        for _ in 0..16 {
            sender
                .try_send(vec![pc_gateway::VoiceCommand::default()])
                .unwrap();
        }
        let leave = client.leave_voice();
        tokio::pin!(leave);
        tokio::select! {
            biased;
            _ = &mut leave => panic!("a full queue should initially block signalling"),
            _ = tokio::task::yield_now() => {}
        }
        assert_eq!(
            client.voice_snapshot().phase,
            "idle",
            "the local generation ends before the wait"
        );
        tokio::time::advance(std::time::Duration::from_secs(5)).await;
        let result = tokio::time::timeout(std::time::Duration::from_millis(1), leave)
            .await
            .expect("the leave wait is bounded");
        assert!(
            result.is_err(),
            "the unqueueable leave reports instead of hanging"
        );
        assert_eq!(
            client.voice_snapshot().phase,
            "idle",
            "the local generation ended despite the queued-out leave"
        );
        client.voice.reset();
    }
    #[test]
    fn shutdown_queues_voice_leave_when_still_in_a_call() {
        rt().block_on(async {
            let (client, mut commands) = client_with_session();
            // Direct-message call (guild 0 -> guild_id: None, seeded DM channel 7).
            client.join_voice(0, 7).unwrap();
            let join_batch = commands.try_recv().unwrap();
            assert_eq!(join_batch[0].channel_id, std::num::NonZeroU64::new(7));
            client.shutdown(false).await;
            let leave_batch = commands
                .try_recv()
                .expect("shutdown must enqueue voice leave before stopping gateway");
            assert_eq!(leave_batch.len(), 1);
            assert_eq!(leave_batch[0].guild_id, None);
            assert_eq!(leave_batch[0].channel_id, None);
            assert_eq!(client.voice_snapshot().phase, "idle");
        });
    }
    #[test]
    fn direct_message_handshake_matches_the_channel_alone() {
        let c = Arc::new(VoiceCoordinator::default());
        c.join(None, 2, 3);
        // A payload naming a guild is foreign to a direct-message call.
        c.dispatch_inner(
            "VOICE_STATE_UPDATE",
            &json!({"guild_id":"1","channel_id":"2","user_id":"3","session_id":"wrong"}),
            false,
        );
        assert!(c.state.lock_recover().session.is_none());
        c.dispatch_inner(
            "VOICE_STATE_UPDATE",
            &json!({"guild_id":null,"channel_id":"2","user_id":"3","session_id":"session"}),
            false,
        );
        assert!(c.state.lock_recover().session.is_some());
        for channel in [json!("44"), json!(null)] {
            c.dispatch_inner(
                "VOICE_SERVER_UPDATE",
                &json!({
                    "channel_id": channel, "endpoint": "other.example", "token": "wrong"
                }),
                false,
            );
            assert!(c.state.lock_recover().server.is_none());
        }
        c.dispatch_inner(
            "VOICE_SERVER_UPDATE",
            &json!({"guild_id":null,"channel_id":"2","endpoint":"invalid.example","token":"secret"}),
            false,
        );
        assert!(c.state.lock_recover().connecting);
        c.dispatch_inner(
            "VOICE_STATE_UPDATE",
            &json!({"guild_id":null,"channel_id":null,"user_id":"3"}),
            false,
        );
        assert_eq!(c.snapshot().phase, "idle");
        c.reset();
    }
    #[test]
    fn the_handshake_names_the_region_and_a_new_call_forgets_it() {
        // The handshake is one-shot per call, so each endpoint needs its own call.
        let region = |endpoint: &str| {
            let c = Arc::new(VoiceCoordinator::default());
            assert_eq!(c.snapshot().region, None);
            c.join(Some(1), 2, 3);
            c.dispatch_inner(
                "VOICE_STATE_UPDATE",
                &json!({"guild_id":"1","channel_id":"2","user_id":"3","session_id":"session"}),
                false,
            );
            c.dispatch_inner(
                "VOICE_SERVER_UPDATE",
                &json!({"guild_id":"1","endpoint":endpoint,"token":"secret"}),
                false,
            );
            let region = c.snapshot().region;
            c.reset();
            assert_eq!(c.snapshot().region, None);
            region
        };
        assert_eq!(region("croatia1234.discord.gg").as_deref(), Some("croatia"));
        assert_eq!(region("us-east1234.discord.gg").as_deref(), Some("us-east"));
        // An endpoint with no usable label names no region rather than an empty one.
        assert_eq!(region("1234.discord.gg"), None);
        // A payload naming another guild never reaches the handshake at all.
        let c = Arc::new(VoiceCoordinator::default());
        c.join(Some(1), 2, 3);
        c.dispatch_inner(
            "VOICE_STATE_UPDATE",
            &json!({"guild_id":"1","channel_id":"2","user_id":"3","session_id":"session"}),
            false,
        );
        c.dispatch_inner(
            "VOICE_SERVER_UPDATE",
            &json!({"guild_id":"9","endpoint":"sydney9.discord.gg","token":"secret"}),
            false,
        );
        assert_eq!(c.snapshot().region, None);
        assert!(!c.state.lock_recover().connecting);
        c.reset();
    }
    #[test]
    fn guild_handshake_still_requires_both_ids() {
        let c = Arc::new(VoiceCoordinator::default());
        c.join(Some(1), 2, 3);
        c.dispatch_inner(
            "VOICE_STATE_UPDATE",
            &json!({"guild_id":null,"channel_id":"2","user_id":"3","session_id":"wrong"}),
            false,
        );
        assert!(c.state.lock_recover().session.is_none());
        c.dispatch_inner(
            "VOICE_STATE_UPDATE",
            &json!({"guild_id":"1","channel_id":"2","user_id":"3","session_id":"session"}),
            false,
        );
        assert!(c.state.lock_recover().session.is_some());
        c.dispatch_inner(
            "VOICE_SERVER_UPDATE",
            &json!({"guild_id":null,"channel_id":"2","endpoint":"invalid.example","token":"secret"}),
            false,
        );
        assert!(!c.state.lock_recover().connecting);
        c.dispatch_inner(
            "VOICE_SERVER_UPDATE",
            &json!({"guild_id":"1","endpoint":"invalid.example","token":"secret"}),
            false,
        );
        assert!(c.state.lock_recover().connecting);
        c.reset();
    }
    #[test]
    fn handshake_filters_and_accepts_either_order_then_cancel_fences() {
        for reverse in [false, true] {
            let c = Arc::new(VoiceCoordinator::default());
            c.join(Some(1), 2, 3);
            let generation = c.snapshot().generation;
            let state =
                json!({"guild_id":"1","channel_id":"2","user_id":"3","session_id":"session"});
            let server = json!({"guild_id":"1","endpoint":"invalid.example","token":"secret"});
            c.dispatch_inner(
                "VOICE_STATE_UPDATE",
                &json!({"guild_id":"1","channel_id":"2","user_id":"4","session_id":"wrong"}),
                false,
            );
            c.dispatch_inner(
                "VOICE_SERVER_UPDATE",
                &json!({"guild_id":"9","endpoint":"bad","token":"bad"}),
                false,
            );
            assert!(c.state.lock_recover().session.is_none());
            assert!(c.state.lock_recover().server.is_none());
            let events = if reverse {
                [
                    ("VOICE_SERVER_UPDATE", &server),
                    ("VOICE_STATE_UPDATE", &state),
                ]
            } else {
                [
                    ("VOICE_STATE_UPDATE", &state),
                    ("VOICE_SERVER_UPDATE", &server),
                ]
            };
            c.dispatch_inner(events[0].0, events[0].1, false);
            assert!(!c.state.lock_recover().connecting);
            c.dispatch_inner(events[1].0, events[1].1, false);
            assert!(c.state.lock_recover().connecting);
            c.reset();
            c.dispatch_inner("VOICE_STATE_UPDATE", &state, false);
            c.dispatch_inner("VOICE_SERVER_UPDATE", &server, false);
            let snapshot = c.snapshot();
            assert_ne!(snapshot.generation, generation);
            assert_eq!(snapshot.phase, "idle");
        }
    }
    #[test]
    fn queued_leave_does_not_clear_replacement_join() {
        rt().block_on(async {
            let coordinator = Arc::new(VoiceCoordinator::default());
            coordinator.join(Some(1), 2, 3);
            let generation = coordinator.snapshot().generation;
            let (sender, mut receiver) = tokio::sync::mpsc::channel::<()>(1);
            sender.send(()).await.unwrap();
            let pending = sender.reserve();
            tokio::pin!(pending);
            assert!(
                tokio::time::timeout(std::time::Duration::from_millis(10), &mut pending)
                    .await
                    .is_err()
            );
            coordinator.join(Some(1), 4, 3);
            receiver.recv().await;
            let permit = pending.await.unwrap();
            coordinator.reset_if_generation(generation);
            drop(permit);
            assert_eq!(coordinator.snapshot().channel, Some(4));
            coordinator.reset();
        });
    }
    #[test]
    fn validates_known_guild_voice_channel() {
        let mut nav = pc_store::NavigationSnapshot::default();
        nav.guilds.push(pc_store::GuildSummary {
            id: 1,
            name: "g".into(),
        });
        nav.channels.push(pc_store::ChannelSummary {
            id: 2,
            guild_id: Some(1),
            name: "voice".into(),
            kind: 2,
        });
        nav.channels.push(pc_store::ChannelSummary {
            id: 3,
            guild_id: Some(1),
            name: "stage".into(),
            kind: 13,
        });
        assert!(validate_channel(&nav, 1, 2).is_ok());
        // A stage channel carries the same audio call as a voice channel.
        assert!(validate_channel(&nav, 1, 3).is_ok());
        for (g, c) in [(0, 2), (1, 0), (9, 2), (1, 9)] {
            assert!(validate_channel(&nav, g, c).is_err());
        }
    }
    #[test]
    fn validates_a_direct_message_channel() {
        let mut nav = pc_store::NavigationSnapshot::default();
        nav.guilds.push(pc_store::GuildSummary {
            id: 1,
            name: "g".into(),
        });
        nav.channels.push(pc_store::ChannelSummary {
            id: 2,
            guild_id: Some(1),
            name: "voice".into(),
            kind: 2,
        });
        nav.channels.push(pc_store::ChannelSummary {
            id: 7,
            guild_id: None,
            name: "dm".into(),
            kind: 1,
        });
        nav.channels.push(pc_store::ChannelSummary {
            id: 8,
            guild_id: None,
            name: "group".into(),
            kind: 3,
        });
        assert_eq!(validate_channel(&nav, 1, 2).unwrap(), Some(1));
        // A direct message and a group direct message both carry a call without a guild.
        assert_eq!(validate_channel(&nav, 0, 7).unwrap(), None);
        assert_eq!(validate_channel(&nav, 1, 8).unwrap(), None);
        for (g, c) in [(0, 0), (0, 9), (1, 9)] {
            assert!(validate_channel(&nav, g, c).is_err());
        }
    }
    #[test]
    fn own_leave_cancels_pending_handshake() {
        let c = Arc::new(VoiceCoordinator::default());
        c.join(Some(1), 2, 3);
        let generation = c.snapshot().generation;
        c.dispatch_inner(
            "VOICE_STATE_UPDATE",
            &json!({"guild_id":"1","channel_id":"2","user_id":"3","session_id":"current"}),
            false,
        );
        c.dispatch_inner(
            "VOICE_STATE_UPDATE",
            &json!({"guild_id":"1","channel_id":null,"user_id":"3"}),
            false,
        );
        assert_eq!(c.snapshot().phase, "idle");
        assert_ne!(c.snapshot().generation, generation);
        c.dispatch_inner(
            "VOICE_SERVER_UPDATE",
            &json!({"guild_id":"1","endpoint":"example","token":"old"}),
            false,
        );
        assert!(c.state.lock_recover().server.is_none());
    }
    #[test]
    fn stale_own_leave_before_new_state_does_not_cancel_join() {
        for server_first in [false, true] {
            let c = Arc::new(VoiceCoordinator::default());
            c.join(Some(1), 2, 3);
            let generation = c.snapshot().generation;
            let server = json!({"guild_id":"1","endpoint":"example","token":"token"});
            if server_first {
                c.dispatch_inner("VOICE_SERVER_UPDATE", &server, false);
            }
            for channel in [serde_json::Value::Null, json!("9")] {
                c.dispatch_inner(
                    "VOICE_STATE_UPDATE",
                    &json!({"guild_id":"1","channel_id":channel,"user_id":"3"}),
                    false,
                );
                assert_eq!(c.snapshot().generation, generation);
                assert_eq!(c.snapshot().phase, "joining");
            }
            c.dispatch_inner(
                "VOICE_STATE_UPDATE",
                &json!({"guild_id":"1","channel_id":"2","user_id":"3","session_id":"new"}),
                false,
            );
            if !server_first {
                c.dispatch_inner("VOICE_SERVER_UPDATE", &server, false);
            }
            assert_eq!(c.snapshot().phase, "connecting");
            c.reset();
        }
    }
    #[test]
    fn speaking_maps_ssrc_to_user_and_leaving_drops_it() {
        let c = Arc::new(VoiceCoordinator::default());
        c.join(Some(1), 2, 3);
        c.dispatch_inner(
            "SPEAKING",
            &json!({"guild_id":"1","channel_id":"2","user_id":"30","ssrc":77,"speaking":1}),
            false,
        );
        assert_eq!(c.state.lock_recover().users.get(&77), Some(&30));
        // Malformed or foreign payloads leave the mapping untouched.
        for payload in [
            json!({"user_id":"30","ssrc":0}),
            json!({"user_id":"0","ssrc":78}),
            json!({"user_id":"30"}),
            json!({"ssrc":79}),
            json!({"user_id":"30","ssrc":"79"}),
            json!({"guild_id":"9","user_id":"30","ssrc":80}),
            json!({"channel_id":"9","user_id":"30","ssrc":81}),
        ] {
            c.dispatch_inner("SPEAKING", &payload, false);
        }
        assert_eq!(c.state.lock_recover().users.len(), 1);
        c.dispatch_inner(
            "VOICE_STATE_UPDATE",
            &json!({"guild_id":"1","channel_id":null,"user_id":"30"}),
            false,
        );
        assert!(c.state.lock_recover().users.is_empty());
        c.reset();
    }
    #[test]
    fn frames_keep_the_identity_from_the_voice_connection() {
        let frames = vec![ReceivedUserPcm {
            user_id: 30,
            ssrc: 77,
            samples: vec![1, 2],
        }];
        assert_eq!(
            map_user_frames(9, frames),
            vec![VoiceUserPcmFrame {
                generation: 9,
                user_id: 30,
                samples: vec![1, 2],
            }]
        );
    }
    #[test]
    fn per_user_receive_survives_deafen_until_the_call_generation_ends() {
        rt().block_on(async {
            let client = PaneClient::new(
                crate::ClientConfig {
                    locale: "en".into(),
                    cache_dir: "".into(),
                },
                Arc::new(Http),
                Arc::new(Ws),
            );
            client.voice.join(Some(1), 2, 3);
            let generation = client.voice.snapshot().generation;
            assert!(
                client
                    .receive_voice_pcm_per_user(generation.wrapping_add(1))
                    .await
                    .is_empty()
            );
            client.voice.state.lock_recover().deafened = true;
            let receiving = client.receive_voice_pcm_per_user(generation);
            tokio::pin!(receiving);
            assert!(
                tokio::time::timeout(std::time::Duration::from_millis(25), &mut receiving)
                    .await
                    .is_err()
            );
            client.voice.reset();
            assert!(
                tokio::time::timeout(std::time::Duration::from_secs(1), receiving)
                    .await
                    .unwrap()
                    .is_empty()
            );
        });
    }
    #[test]
    fn video_assignment_alone_does_not_make_the_media_transport_ready() {
        assert_eq!(video_state(None), VoiceVideoState::default());
        assert_eq!(
            video_state(Some(pc_voice::VideoState {
                ssrc: 77,
                port: 50000,
                rtcp_port: 50001,
                sink_wants: Some(2500),
            })),
            VoiceVideoState {
                ready: false,
                ssrc: Some(77),
                sink_wants: Some(2500),
            }
        );
    }
    #[test]
    fn snapshot_exposes_the_endpoint_host_but_not_the_token() {
        let c = Arc::new(VoiceCoordinator::default());
        c.join(Some(1), 2, 3);
        assert_eq!(c.snapshot().connection, VoiceConnectionInfo::default());
        c.state.lock_recover().server = Some((
            "c-fra03-1234.discord.media:443".into(),
            pc_voice::Secret::new("token"),
        ));
        let info = c.snapshot().connection;
        assert_eq!(info.endpoint.as_deref(), Some("c-fra03-1234.discord.media"));
        assert_eq!(info.ping_ms, None);
        c.reset();
    }
    #[test]
    fn snapshot_reports_video_not_ready_before_any_opcode() {
        let c = Arc::new(VoiceCoordinator::default());
        c.join(Some(1), 2, 3);
        assert!(!c.snapshot().video.ready);
        assert_eq!(c.snapshot().video, VoiceVideoState::default());
        c.reset();
    }
    #[derive(Default)]
    struct FakeDatagram {
        sent: Mutex<Vec<(Vec<u8>, std::net::SocketAddr)>>,
    }
    #[async_trait::async_trait]
    impl pc_voice::driver::Datagram for FakeDatagram {
        async fn send_to(
            &self,
            data: &[u8],
            peer: std::net::SocketAddr,
        ) -> Result<usize, pc_transport::TransportError> {
            self.sent.lock_recover().push((data.to_vec(), peer));
            Ok(data.len())
        }
        async fn recv_from(
            &self,
            _: &mut [u8],
        ) -> Result<(usize, std::net::SocketAddr), pc_transport::TransportError> {
            std::future::pending().await
        }
    }
    fn learned_video() -> pc_voice::VideoState {
        pc_voice::VideoState {
            ssrc: 77,
            port: 50_000,
            rtcp_port: 50_001,
            sink_wants: None,
        }
    }
    #[test]
    fn video_frames_are_refused_without_signalling_or_a_transport() {
        rt().block_on(async {
            let (client, mut commands) = client_with_session();
            client.join_voice(1, 2).unwrap();
            commands.try_recv().unwrap();
            let generation = client.voice_snapshot().generation;
            // No video signalling has been learned.
            assert!(
                client
                    .submit_voice_video_frame(generation, 0, vec![0x65; 4])
                    .await
                    .is_err()
            );
            // Signalling without a transport is still not a send path.
            client.voice.state.lock_recover().video = Some(learned_video());
            assert!(
                client
                    .submit_voice_video_frame(generation, 0, vec![0x65; 4])
                    .await
                    .is_err()
            );
            // A stale generation is refused before anything else.
            assert!(
                client
                    .submit_voice_video_frame(generation.wrapping_add(1), 0, vec![0x65; 4])
                    .await
                    .is_err()
            );
            client.voice.reset();
        });
    }
    #[test]
    fn video_frames_report_the_packet_count_when_a_transport_is_attached() {
        rt().block_on(async {
            let (client, mut commands) = client_with_session();
            client.join_voice(1, 2).unwrap();
            commands.try_recv().unwrap();
            let generation = client.voice_snapshot().generation;
            let socket = Arc::new(FakeDatagram::default());
            let mut owner = pc_voice::aead::SenderOwner::new();
            owner
                .install(
                    1,
                    pc_voice::Mode::Aes256GcmRtpSize,
                    pc_voice::TransportKey([5; 32]),
                    pc_voice::aead::CounterEncoding::LittleEndian,
                )
                .unwrap();
            let stream = VideoSender::new(
                socket.clone(),
                "127.0.0.1".parse().unwrap(),
                learned_video(),
                96,
            )
            .unwrap();
            {
                let mut s = client.voice.state.lock_recover();
                s.video = Some(learned_video());
                s.video_transport = Some(Arc::new(tokio::sync::Mutex::new(VideoTransport {
                    sender: owner,
                    generation: 1,
                    stream,
                })));
            }
            // The packetizer fixture has transport encryption only.
            assert!(!client.voice_snapshot().video.ready);
            assert_eq!(
                client
                    .submit_voice_video_frame(generation, 0, vec![0x65; 40])
                    .await
                    .unwrap(),
                1
            );
            let sent = socket.sent.lock_recover();
            assert_eq!(sent.len(), 1);
            assert_eq!(sent[0].1.port(), 50_000);
            client.voice.reset();
        });
    }
    #[test]
    fn video_frames_drain_once_and_map_to_users() {
        rt().block_on(async {
            let (client, mut commands) = client_with_session();
            client.join_voice(1, 2).unwrap();
            commands.try_recv().unwrap();
            let generation = client.voice_snapshot().generation;
            // No receiver is attached, so the drain is empty.
            assert!(client.receive_voice_video_frames(generation).is_empty());
            let mut owner = pc_voice::aead::SenderOwner::new();
            owner
                .install(
                    1,
                    pc_voice::Mode::Aes256GcmRtpSize,
                    pc_voice::TransportKey([5; 32]),
                    pc_voice::aead::CounterEncoding::LittleEndian,
                )
                .unwrap();
            let sender = owner.sender(1).unwrap();
            let mut stream = pc_voice::video::VideoStream::new(77, 96);
            let mut packets = Vec::new();
            stream.packetize(&[0x65; 40], &mut packets).unwrap();
            let datagram = pc_voice::video::encrypt_packet(sender, 77, &packets[0]).unwrap();
            let mut receiver = VideoReceiver::new(
                77,
                pc_voice::Mode::Aes256GcmRtpSize,
                pc_voice::TransportKey([5; 32]),
                pc_voice::aead::CounterEncoding::LittleEndian,
            )
            .unwrap();
            assert!(receiver.receive(0, &datagram).unwrap());
            {
                let mut s = client.voice.state.lock_recover();
                s.users.insert(77, 30);
                s.video_receive = Some(receiver);
            }
            assert_eq!(
                client.receive_voice_video_frames(generation),
                vec![VoiceVideoFrame {
                    generation,
                    user_id: 30,
                    timestamp: 0,
                    codec: "H264".into(),
                    data: vec![0x65; 40],
                }]
            );
            // The drain empties, and a stale generation returns nothing.
            assert!(client.receive_voice_video_frames(generation).is_empty());
            assert!(
                client
                    .receive_voice_video_frames(generation.wrapping_add(1))
                    .is_empty()
            );
            client.voice.reset();
        });
    }
    #[test]
    fn direct_message_join_requests_call_connect_and_fails_fast_on_call_delete() {
        rt().block_on(async {
            let (client, mut commands) = client_with_session();
            // Guild join sets self_video: Some(false) without op 13 call_connect.
            client.join_voice(1, 2).unwrap();
            let guild_batch = commands.try_recv().unwrap();
            assert_eq!(guild_batch.len(), 1);
            assert_eq!(guild_batch[0].self_video, Some(false));
            assert!(!guild_batch[0].call_connect);
            client.voice.reset();

            // Direct-message join requests op 13 call_connect + self_video: Some(false).
            client.join_voice(0, 7).unwrap();
            let dm_batch = commands.try_recv().unwrap();
            let join = dm_batch.last().unwrap();
            assert_eq!(join.guild_id, None);
            assert_eq!(join.channel_id, NonZeroU64::new(7));
            assert_eq!(join.self_video, Some(false));
            assert!(join.call_connect);

            // CALL_DELETE before any voice session fails immediately instead of waiting 20 s.
            client.voice.dispatch_inner(
                "CALL_DELETE",
                &serde_json::json!({"channel_id":"7"}),
                false,
            );
            let snapshot = client.voice_snapshot();
            assert_eq!(snapshot.phase, "failed");
            assert_eq!(snapshot.error.as_deref(), Some("Call could not be started"));

            // Diagnostics report the milestones without exposing secrets.
            let lines = client.take_voice_diagnostics();
            assert!(lines.iter().any(|l| l.contains("direct-message call")));
            assert!(lines.iter().any(|l| l.contains("CALL_DELETE")));
            assert!(
                lines
                    .iter()
                    .any(|l| l.contains("Call could not be started"))
            );
            assert!(client.take_voice_diagnostics().is_empty());
            client.voice.reset();
        });
    }
    #[test]
    fn voice_diagnostics_omit_secrets_and_name_missing_handshake_half() {
        let mut s = State::default();
        assert_eq!(
            timeout_message(&s),
            "Voice connection timed out (no voice session or server from Discord)"
        );
        s.session = Some(pc_voice::Secret::new("secret-session-token"));
        assert_eq!(
            timeout_message(&s),
            "Voice connection timed out (no voice server from Discord)"
        );
        s.session = None;
        s.server = Some((
            "rotterdam123.discord.media:443".into(),
            pc_voice::Secret::new("secret-voice-token"),
        ));
        assert_eq!(
            timeout_message(&s),
            "Voice connection timed out (no voice session from Discord)"
        );

        rt().block_on(async {
            let (client, mut commands) = client_with_session();
            client.join_voice(1, 2).unwrap();
            commands.try_recv().unwrap();
            client.voice.dispatch_inner(
                "VOICE_STATE_UPDATE",
                &serde_json::json!({"guild_id":"1","channel_id":"2","user_id":"3","session_id":"super-secret-sess"}),
                false,
            );
            client.voice.dispatch_inner(
                "VOICE_SERVER_UPDATE",
                &serde_json::json!({"guild_id":"1","endpoint":"secret-host.discord.media:443","token":"super-secret-tok"}),
                false,
            );
            client.voice.dispatch_inner(
                "CALL_UPDATE",
                &serde_json::json!({"channel_id":"2","super-secret-key":true,"nested":{"super-secret":1}}),
                false,
            );
            let joined = client.take_voice_diagnostics().join("\n");
            assert!(joined.contains("CALL_UPDATE"));
            assert!(!joined.contains("super-secret-key"));
            assert!(joined.contains("own VOICE_STATE_UPDATE"));
            assert!(joined.contains("VOICE_SERVER_UPDATE"));
            assert!(!joined.contains("super-secret-sess"));
            assert!(!joined.contains("super-secret-tok"));
            assert!(!joined.contains("secret-host.discord.media"));
            client.voice.reset();
        });
    }
    #[test]
    fn voice_server_migration_pauses_on_null_and_bumps_generation_on_new_endpoint() {
        let c = Arc::new(VoiceCoordinator::default());
        c.join(Some(1), 2, 3);
        c.dispatch_inner(
            "VOICE_STATE_UPDATE",
            &json!({"guild_id":"1","channel_id":"2","user_id":"3","session_id":"s1"}),
            false,
        );
        c.dispatch_inner(
            "VOICE_SERVER_UPDATE",
            &json!({"guild_id":"1","endpoint":"warsaw1.discord.media:443","token":"tok1"}),
            false,
        );
        let initial = c.snapshot();
        assert_eq!(initial.phase, "connecting");
        assert_eq!(initial.region.as_deref(), Some("warsaw"));

        // Discord temporarily clears endpoint during migration: call stays active in joining phase.
        c.dispatch_inner(
            "VOICE_SERVER_UPDATE",
            &json!({"guild_id":"1","endpoint":null,"token":"tok1"}),
            false,
        );
        let paused = c.snapshot();
        assert_eq!(paused.channel, Some(2));
        assert_eq!(paused.phase, "joining");
        assert_ne!(paused.generation, initial.generation);
        assert!(paused.error.is_none());

        // Replacement endpoint arrives: reconnects immediately with bumped generation and new region.
        c.dispatch_inner(
            "VOICE_SERVER_UPDATE",
            &json!({"guild_id":"1","endpoint":"frankfurt2.discord.media:443","token":"tok2"}),
            false,
        );
        let migrated = c.snapshot();
        assert_eq!(migrated.channel, Some(2));
        assert_eq!(migrated.phase, "connecting");
        assert_eq!(migrated.region.as_deref(), Some("frankfurt"));

        // Direct migration (without intermediate null) also bumps generation and updates server.
        c.dispatch_inner(
            "VOICE_SERVER_UPDATE",
            &json!({"guild_id":"1","endpoint":"rotterdam3.discord.media:443","token":"tok3"}),
            false,
        );
        let migrated_direct = c.snapshot();
        assert_eq!(migrated_direct.channel, Some(2));
        assert_eq!(migrated_direct.phase, "connecting");
        assert_eq!(migrated_direct.region.as_deref(), Some("rotterdam"));
        assert_ne!(migrated_direct.generation, migrated.generation);
        c.reset();
    }
    #[test]
    fn moderator_move_updates_target_channel_without_dropping_call() {
        let c = Arc::new(VoiceCoordinator::default());
        c.join(Some(1), 2, 3);
        c.dispatch_inner(
            "VOICE_STATE_UPDATE",
            &json!({"guild_id":"1","channel_id":"2","user_id":"3","session_id":"s1"}),
            false,
        );
        c.dispatch_inner(
            "VOICE_SERVER_UPDATE",
            &json!({"guild_id":"1","endpoint":"warsaw1.discord.media:443","token":"tok1"}),
            false,
        );
        let moved = c.dispatch_inner(
            "VOICE_STATE_UPDATE",
            &json!({"guild_id":"1","channel_id":"99","user_id":"3","session_id":"s1"}),
            false,
        );
        assert!(moved);
        let snap = c.snapshot();
        assert_eq!(snap.channel, Some(99));
        assert_eq!(snap.phase, "connecting");

        // Another device taking over (different session_id) still clears the local call.
        let replaced = c.dispatch_inner(
            "VOICE_STATE_UPDATE",
            &json!({"guild_id":"1","channel_id":"99","user_id":"3","session_id":"other-device"}),
            false,
        );
        assert!(!replaced);
        assert_eq!(c.snapshot().phase, "idle");
        assert_eq!(c.snapshot().channel, None);
    }
    #[test]
    fn leave_while_gateway_disconnected_flushes_after_resume() {
        rt().block_on(async {
            let (client, mut commands) = client_with_session();
            client.join_voice(0, 7).unwrap();
            let _ = commands.try_recv().unwrap();
            // Simulate transient gateway disconnect.
            client
                .gateway_ready
                .store(false, std::sync::atomic::Ordering::Release);
            client.leave_voice().await.unwrap();
            assert_eq!(client.voice_snapshot().phase, "idle");
            assert!(
                commands.try_recv().is_err(),
                "leave while disconnected is deferred until resume"
            );
            // Simulate ProjectionReady after RESUMED.
            let sender = client
                .lifecycle
                .lock_recover()
                .session
                .as_ref()
                .unwrap()
                .voice_commands
                .clone();
            client.voice.flush_after_resume(&sender);
            let flushed = commands
                .try_recv()
                .expect("deferred leave must flush on gateway resume");
            assert_eq!(flushed.len(), 1);
            assert_eq!(flushed[0].guild_id, None);
            assert_eq!(flushed[0].channel_id, None);
        });
    }
    #[test]
    fn concurrent_leave_and_shutdown_always_emits_leave_command() {
        rt().block_on(async {
            let (client, mut commands) = client_with_session();
            client.join_voice(0, 7).unwrap();
            let _ = commands.try_recv().unwrap();
            let c1 = client.clone();
            let c2 = client.clone();
            let (leave_res, ()) = tokio::join!(c1.leave_voice(), c2.shutdown(false));
            let _ = leave_res;
            let mut leaves = 0;
            while let Ok(batch) = commands.try_recv() {
                if batch
                    .iter()
                    .any(|cmd| cmd.channel_id.is_none() && cmd.stream.is_none())
                {
                    leaves += 1;
                }
            }
            assert_eq!(
                leaves, 1,
                "concurrent leave_voice and shutdown must emit exactly one leave command"
            );
        });
    }
    struct Http;
    #[async_trait::async_trait]
    impl crate::HttpTransport for Http {
        async fn send(
            &self,
            _: crate::HttpRequest,
        ) -> Result<crate::HttpResponse, crate::TransportError> {
            Ok(crate::HttpResponse {
                status: 204,
                headers: vec![],
                body: vec![],
            })
        }
    }
    struct Ws;
    #[async_trait::async_trait]
    impl crate::WsTransport for Ws {
        async fn connect(
            &self,
            _: String,
            _: Vec<crate::HttpHeader>,
            _: u32,
        ) -> Result<Arc<crate::WsConnectionHandle>, crate::TransportError> {
            Err(crate::TransportError::Closed {
                code: 1006,
                reason: "fake".into(),
            })
        }
    }
}
