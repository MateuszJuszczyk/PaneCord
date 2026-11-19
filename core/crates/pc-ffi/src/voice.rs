use crate::{CoreError, PaneClient, rt};
use pc_voice::runtime::{ConnectionInfo, ReceivedUserPcm, VoiceRuntime};
use pc_voice::video::{SendError, VideoReceiver, VideoSender};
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
    pub error: Option<String>,
    /// The region the voice server named, derived from its endpoint host. Empty
    /// until the call connects, and empty for an endpoint with no usable label.
    pub region: Option<String>,
    pub video: VoiceVideoState,
}
/// Video signalling for the current call. `ready` means the video SSRC has been
/// learned; it says nothing about media, which no transport carries yet.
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
/// One encoded video frame received from a remote speaker. The bytes are the
/// encoded H.264 NAL unit; no decoder is attached.
#[derive(Clone, Debug, PartialEq, Eq, uniffi::Record)]
pub struct VoiceVideoFrame {
    pub generation: u64,
    pub user_id: u64,
    /// The RTP timestamp every packet of the frame carried.
    pub timestamp: u32,
    pub data: Vec<u8>,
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
    /// Video signalling for the current call. The live transport does not ask for
    /// video, so nothing fills this in yet.
    video: Option<pc_voice::VideoState>,
    /// Video send path for the current call. Nothing attaches one yet: the live
    /// runtime owns no video socket or transport key.
    video_transport: Option<Arc<tokio::sync::Mutex<VideoTransport>>>,
    /// Video receive path for the current call. Nothing attaches one yet: the
    /// live runtime owns no video socket or transport key.
    video_receive: Option<VideoReceiver>,
    /// The region of the connected voice server, learned from the endpoint the
    /// gateway handed over. Cleared with the rest of the call.
    region: Option<String>,
    muted: bool,
    deafened: bool,
    /// Whether the screen is being shared. It rides the same voice state update as
    /// the mute flags, so a mute change has to carry the current value forward.
    streaming: bool,
    error: Option<String>,
    task: Option<tokio::task::JoinHandle<()>>,
}
/// The video send path for one call. The transport key is installed once and the
/// same sender is reused for every frame, so the nonce counter advances instead
/// of restarting.
struct VideoTransport {
    sender: pc_voice::aead::SenderOwner,
    generation: u64,
    stream: VideoSender,
}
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
    state: Mutex<State>,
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
/// Attach the user behind each SSRC. Frames for unknown SSRCs are dropped.
fn map_user_frames(
    generation: u64,
    users: &HashMap<u32, u64>,
    frames: Vec<ReceivedUserPcm>,
) -> Vec<VoiceUserPcmFrame> {
    frames
        .into_iter()
        .filter_map(|frame| {
            let user_id = *users.get(&frame.ssrc)?;
            Some(VoiceUserPcmFrame {
                generation,
                user_id,
                samples: frame.samples,
            })
        })
        .collect()
}
/// Report the learned video signalling. An absent SSRC is not readiness, even
/// when a sink-wants bitrate arrived first.
fn video_state(video: Option<pc_voice::VideoState>) -> VoiceVideoState {
    video.map_or_default(|v| VoiceVideoState {
        ready: true,
        ssrc: Some(v.ssrc),
        sink_wants: v.sink_wants,
    })
}
impl VoiceCoordinator {
    fn clear(s: &mut State) {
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
        s.video = None;
        s.video_transport = None;
        s.video_receive = None;
        s.region = None;
        // A new call starts with no screen share, whatever the last one was doing.
        s.streaming = false;
        s.error = None;
    }
    pub(crate) fn reset(&self) {
        Self::clear(&mut self.state.lock().unwrap());
    }
    fn reset_if_generation(&self, generation: u64) {
        let mut state = self.state.lock().unwrap();
        if state.generation == generation {
            Self::clear(&mut state);
        }
    }
    fn join(self: &Arc<Self>, guild: Option<u64>, channel: u64, user: u64) {
        let mut s = self.state.lock().unwrap();
        Self::clear(&mut s);
        s.target = Some((guild, channel, user));
        let generation = s.generation;
        let owner = Arc::downgrade(self);
        s.task = Some(rt().spawn(async move {
            tokio::time::sleep(std::time::Duration::from_secs(20)).await;
            if let Some(owner) = owner.upgrade() {
                let mut s = owner.state.lock().unwrap();
                if s.generation == generation && s.runtime.is_none() {
                    s.connecting = false;
                    s.session = None;
                    s.server = None;
                    s.error = Some("Voice connection timed out".into());
                }
            }
        }));
    }
    pub(crate) fn dispatch(self: &Arc<Self>, kind: &str, d: &serde_json::Value) {
        self.dispatch_inner(kind, d, true);
    }
    fn dispatch_inner(self: &Arc<Self>, kind: &str, d: &serde_json::Value, connect: bool) {
        let mut s = self.state.lock().unwrap();
        let Some((guild, channel, user)) = s.target else {
            return;
        };
        if kind == "VOICE_STATE_UPDATE"
            && id(d, "guild_id") == guild
            && id(d, "user_id") == Some(user)
            && id(d, "channel_id") != Some(channel)
            && (s.session.is_some() || s.connecting || s.runtime.is_some())
        {
            Self::clear(&mut s);
            return;
        }
        if kind == "SPEAKING" {
            learn_ssrc(&mut s, guild, channel, d);
            return;
        }
        if kind == "VOICE_STATE_UPDATE"
            && id(d, "guild_id") == guild
            && let Some(other) = id(d, "user_id").filter(|u| *u != user)
            && id(d, "channel_id") != Some(channel)
        {
            s.users.retain(|_, mapped| *mapped != other);
        }
        if s.connecting || s.runtime.is_some() || s.error.is_some() {
            return;
        }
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
            "VOICE_SERVER_UPDATE" if id(d, "guild_id") == guild => {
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
            _ => return,
        }
        let (Some(session), Some((endpoint, token))) = (s.session.clone(), s.server.clone()) else {
            return;
        };
        s.connecting = true;
        if !connect {
            return;
        }
        if let Some(task) = s.task.take() {
            task.abort();
        }
        let generation = s.generation;
        let owner = Arc::clone(self);
        s.task = Some(rt().spawn(async move {
            let result = tokio::time::timeout(
                std::time::Duration::from_secs(20),
                VoiceRuntime::connect(ConnectionInfo {
                    // A direct-message call identifies its voice server by the channel id.
                    guild: guild.unwrap_or(channel),
                    channel,
                    user,
                    session,
                    endpoint,
                    token,
                }),
            )
            .await;
            let mut s = owner.state.lock().unwrap();
            if s.generation != generation {
                if let Ok(Ok(mut runtime)) = result {
                    runtime.shutdown();
                }
                return;
            }
            s.connecting = false;
            match result {
                Ok(Ok(mut runtime)) => {
                    runtime.mute(s.muted || s.deafened);
                    s.runtime = Some(runtime);
                }
                _ => s.error = Some("Voice connection failed".into()),
            }
        }));
    }
    fn snapshot(&self) -> VoiceSnapshot {
        let s = self.state.lock().unwrap();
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
            region: s.region.clone(),
            video: video_state(s.video),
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
    pub fn join_voice(&self, guild: u64, channel: u64) -> Result<(), CoreError> {
        let lifecycle = self.lifecycle.lock().unwrap();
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
        let state = self.voice.snapshot();
        let mut batch = Vec::with_capacity(2);
        // A call is active when it names a channel; a direct-message call has no guild.
        let previous = state.channel.map(|active| (state.guild, active));
        if let Some((old_guild, _)) = previous.filter(|(old_guild, _)| *old_guild != guild) {
            batch.push(command(old_guild, None, state.muted, state.deafened, false));
        }
        // A call starts with no screen share, whatever the previous one was doing.
        batch.push(command(
            guild,
            Some(channel),
            state.muted,
            state.deafened,
            false,
        ));
        let permit = session
            .voice_commands
            .try_reserve()
            .map_err(|_| invalid("Voice command queue unavailable"))?;
        self.voice.join(guild, channel, user);
        permit.send(batch);
        Ok(())
    }
    pub async fn leave_voice(&self) -> Result<(), CoreError> {
        let (sender, generation) = {
            let lifecycle = self.lifecycle.lock().unwrap();
            (
                lifecycle.session.as_ref().map(|s| s.voice_commands.clone()),
                self.voice.snapshot().generation,
            )
        };
        let Some(sender) = sender else {
            self.voice.reset_if_generation(generation);
            return Ok(());
        };
        let permit = sender
            .reserve()
            .await
            .map_err(|_| invalid("Voice command queue unavailable"))?;
        let lifecycle = self.lifecycle.lock().unwrap();
        let snapshot = self.voice.snapshot();
        // A join may have replaced this call while queue capacity was awaited.
        if snapshot.generation != generation {
            return Ok(());
        }
        if let (Some(session), Some(_)) = (&lifecycle.session, snapshot.channel)
            && session.voice_commands.same_channel(&sender)
        {
            permit.send(vec![command(
                snapshot.guild,
                None,
                snapshot.muted,
                snapshot.deafened,
                false,
            )]);
        }
        self.voice.reset_if_generation(generation);
        Ok(())
    }
    pub fn set_voice_controls(&self, muted: bool, deafened: bool) -> Result<(), CoreError> {
        let lifecycle = self.lifecycle.lock().unwrap();
        let session = lifecycle
            .session
            .as_ref()
            .ok_or_else(|| invalid("Gateway is not running"))?;
        let mut s = self.voice.state.lock().unwrap();
        if let Some((guild, channel, _)) = s.target {
            session
                .voice_commands
                .try_send(vec![command(
                    guild,
                    Some(channel),
                    muted,
                    deafened,
                    s.streaming,
                )])
                .map_err(|_| invalid("Voice command queue unavailable"))?;
        }
        if s.deafened
            && !deafened
            && let Some(runtime) = &mut s.runtime
        {
            while runtime.try_receive_pcm().is_some() {}
        }
        s.muted = muted;
        s.deafened = deafened;
        if let Some(runtime) = &mut s.runtime {
            runtime.mute(muted || deafened);
        }
        Ok(())
    }
    /// Tell Discord whether the screen is being shared. The flag rides the same
    /// voice state update as the mute flags, so it is sent only while a call is
    /// active and is carried forward by every later mute change.
    pub fn set_self_stream(&self, self_stream: bool) -> Result<(), CoreError> {
        let lifecycle = self.lifecycle.lock().unwrap();
        let session = lifecycle
            .session
            .as_ref()
            .ok_or_else(|| invalid("Gateway is not running"))?;
        let mut s = self.voice.state.lock().unwrap();
        if let Some((guild, channel, _)) = s.target {
            session
                .voice_commands
                .try_send(vec![command(
                    guild,
                    Some(channel),
                    s.muted,
                    s.deafened,
                    self_stream,
                )])
                .map_err(|_| invalid("Voice command queue unavailable"))?;
        }
        s.streaming = self_stream;
        Ok(())
    }
    pub fn voice_snapshot(&self) -> VoiceSnapshot {
        self.voice.snapshot()
    }
    pub fn submit_voice_pcm(&self, generation: u64, samples: Vec<i16>) -> Result<(), CoreError> {
        if samples.len() != 1920 {
            return Err(invalid("Expected 1920 interleaved PCM samples"));
        }
        let s = self.voice.state.lock().unwrap();
        if generation != s.generation || s.muted || s.deafened {
            return Err(invalid("Voice session is inactive or muted"));
        }
        s.runtime
            .as_ref()
            .ok_or_else(|| invalid("Voice session is not ready"))?
            .send_pcm(&samples)
            .map_err(|_| invalid("Voice audio queue unavailable"))
    }
    /// Packetize, encrypt and send one encoded video frame. Returns the number of
    /// packets sent. The live runtime attaches no video socket or transport key,
    /// so this reports that the video transport is not ready until one is wired in.
    pub async fn submit_voice_video_frame(
        &self,
        generation: u64,
        frame: Vec<u8>,
    ) -> Result<u32, CoreError> {
        let transport = {
            let s = self.voice.state.lock().unwrap();
            if generation != s.generation || s.target.is_none() {
                return Err(invalid("Voice session is inactive"));
            }
            let video = s
                .video
                .ok_or_else(|| invalid("Video signalling is not ready"))?;
            if !video.is_sendable() {
                return Err(invalid("Video signalling is not ready"));
            }
            s.video_transport
                .clone()
                .ok_or_else(|| invalid("Video transport is not ready"))?
        };
        let mut transport = transport.lock().await;
        transport
            .send(&frame)
            .await
            .map(|count| count as u32)
            .map_err(|error| invalid(&format!("Video frame was not sent: {error:?}")))
    }
    pub async fn receive_voice_pcm(&self, generation: u64) -> Option<VoicePcmFrame> {
        loop {
            {
                let mut s = self.voice.state.lock().unwrap();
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
                let deafened = s.deafened;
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
            {
                let mut s = self.voice.state.lock().unwrap();
                if generation != s.generation
                    || s.target.is_none()
                    || s.error.is_some()
                    || s.deafened
                {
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
                let frames = s
                    .runtime
                    .as_mut()
                    .and_then(|r| r.try_receive_pcm_per_user());
                if let Some(frames) = frames {
                    let mapped = map_user_frames(generation, &s.users, frames);
                    if !mapped.is_empty() {
                        return mapped;
                    }
                }
            }
            tokio::time::sleep(std::time::Duration::from_millis(10)).await;
        }
    }
    /// Encoded video frames received since the last call, drained without
    /// blocking. Empty when the call cannot deliver video, matching the
    /// conditions under which `receive_voice_pcm_per_user` returns an empty
    /// list, and empty while no video receiver is attached. Frames whose SSRC
    /// has no known user are dropped, as on the audio path.
    pub fn receive_voice_video_frames(&self, generation: u64) -> Vec<VoiceVideoFrame> {
        let mut s = self.voice.state.lock().unwrap();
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
        let frames = match s.video_receive.as_mut() {
            Some(receiver) => receiver.drain(),
            None => return Vec::new(),
        };
        frames
            .into_iter()
            .filter_map(|frame| {
                let user_id = *s.users.get(&frame.ssrc)?;
                Some(VoiceVideoFrame {
                    generation,
                    user_id,
                    timestamp: frame.timestamp,
                    data: frame.data,
                })
            })
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    /// A client with a running session, one guild voice channel and one direct message.
    fn client_with_session() -> (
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
            .gateway_ready
            .store(true, std::sync::atomic::Ordering::Release);
        let (voice_commands, commands) = tokio::sync::mpsc::channel(16);
        let (stop, _stop_rx) = tokio::sync::watch::channel(false);
        client.lifecycle.lock().unwrap().session = Some(crate::SessionTask {
            stop,
            task: rt().spawn(async {}),
            voice_commands,
            presence_commands: pc_gateway::presence_commands().0,
            member_requests: pc_gateway::member_requests().0,
        });
        (client, commands)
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
    fn direct_message_handshake_matches_the_channel_alone() {
        let c = Arc::new(VoiceCoordinator::default());
        c.join(None, 2, 3);
        // A payload naming a guild is foreign to a direct-message call.
        c.dispatch_inner(
            "VOICE_STATE_UPDATE",
            &json!({"guild_id":"1","channel_id":"2","user_id":"3","session_id":"wrong"}),
            false,
        );
        assert!(c.state.lock().unwrap().session.is_none());
        c.dispatch_inner(
            "VOICE_STATE_UPDATE",
            &json!({"guild_id":null,"channel_id":"2","user_id":"3","session_id":"session"}),
            false,
        );
        assert!(c.state.lock().unwrap().session.is_some());
        c.dispatch_inner(
            "VOICE_SERVER_UPDATE",
            &json!({"guild_id":null,"channel_id":"2","endpoint":"invalid.example","token":"secret"}),
            false,
        );
        assert!(c.state.lock().unwrap().connecting);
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
        assert!(!c.state.lock().unwrap().connecting);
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
        assert!(c.state.lock().unwrap().session.is_none());
        c.dispatch_inner(
            "VOICE_STATE_UPDATE",
            &json!({"guild_id":"1","channel_id":"2","user_id":"3","session_id":"session"}),
            false,
        );
        assert!(c.state.lock().unwrap().session.is_some());
        c.dispatch_inner(
            "VOICE_SERVER_UPDATE",
            &json!({"guild_id":null,"channel_id":"2","endpoint":"invalid.example","token":"secret"}),
            false,
        );
        assert!(!c.state.lock().unwrap().connecting);
        c.dispatch_inner(
            "VOICE_SERVER_UPDATE",
            &json!({"guild_id":"1","endpoint":"invalid.example","token":"secret"}),
            false,
        );
        assert!(c.state.lock().unwrap().connecting);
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
            assert!(c.state.lock().unwrap().session.is_none());
            assert!(c.state.lock().unwrap().server.is_none());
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
            assert!(!c.state.lock().unwrap().connecting);
            c.dispatch_inner(events[1].0, events[1].1, false);
            assert!(c.state.lock().unwrap().connecting);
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
        assert!(c.state.lock().unwrap().server.is_none());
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
        assert_eq!(c.state.lock().unwrap().users.get(&77), Some(&30));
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
        assert_eq!(c.state.lock().unwrap().users.len(), 1);
        c.dispatch_inner(
            "VOICE_STATE_UPDATE",
            &json!({"guild_id":"1","channel_id":null,"user_id":"30"}),
            false,
        );
        assert!(c.state.lock().unwrap().users.is_empty());
        c.reset();
    }
    #[test]
    fn frames_for_unmapped_ssrcs_are_dropped() {
        let mut users = HashMap::new();
        users.insert(77, 30);
        let frames = vec![
            ReceivedUserPcm {
                ssrc: 77,
                samples: vec![1, 2],
            },
            ReceivedUserPcm {
                ssrc: 78,
                samples: vec![3, 4],
            },
        ];
        assert_eq!(
            map_user_frames(9, &users, frames),
            vec![VoiceUserPcmFrame {
                generation: 9,
                user_id: 30,
                samples: vec![1, 2],
            }]
        );
    }
    #[test]
    fn stale_generation_returns_no_per_user_frames() {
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
            client.voice.reset();
        });
    }
    #[test]
    fn video_state_reports_readiness_only_once_the_ssrc_is_known() {
        assert_eq!(video_state(None), VoiceVideoState::default());
        assert_eq!(
            video_state(Some(pc_voice::VideoState {
                ssrc: 77,
                port: 50000,
                rtcp_port: 50001,
                sink_wants: Some(2500),
            })),
            VoiceVideoState {
                ready: true,
                ssrc: Some(77),
                sink_wants: Some(2500),
            }
        );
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
            self.sent.lock().unwrap().push((data.to_vec(), peer));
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
                    .submit_voice_video_frame(generation, vec![0x65; 4])
                    .await
                    .is_err()
            );
            // Signalling without a transport is still not a send path.
            client.voice.state.lock().unwrap().video = Some(learned_video());
            assert!(
                client
                    .submit_voice_video_frame(generation, vec![0x65; 4])
                    .await
                    .is_err()
            );
            // A stale generation is refused before anything else.
            assert!(
                client
                    .submit_voice_video_frame(generation.wrapping_add(1), vec![0x65; 4])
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
                let mut s = client.voice.state.lock().unwrap();
                s.video = Some(learned_video());
                s.video_transport = Some(Arc::new(tokio::sync::Mutex::new(VideoTransport {
                    sender: owner,
                    generation: 1,
                    stream,
                })));
            }
            assert_eq!(
                client
                    .submit_voice_video_frame(generation, vec![0x65; 40])
                    .await
                    .unwrap(),
                1
            );
            let sent = socket.sent.lock().unwrap();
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
                let mut s = client.voice.state.lock().unwrap();
                s.users.insert(77, 30);
                s.video_receive = Some(receiver);
            }
            assert_eq!(
                client.receive_voice_video_frames(generation),
                vec![VoiceVideoFrame {
                    generation,
                    user_id: 30,
                    timestamp: 0,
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
