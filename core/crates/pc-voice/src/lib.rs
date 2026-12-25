//! Offline voice control state machine. It performs no I/O or cryptography.
use std::fmt;

pub mod aead;
mod camera;
pub use camera::{ConnectionStats, VideoQuality};
pub mod control;
pub mod driver;
pub mod feedback;
pub mod media;
pub mod nack;
pub mod owner;
pub mod packet;
pub mod playout;
pub mod rtcp;
pub mod runtime;
pub mod session;
pub mod transport_feedback;
pub mod video;
pub mod video_codec;
pub mod video_sps;
pub mod voice_message;
pub mod wire;

/// A credential whose debug representation never exposes its contents.
#[derive(Clone, PartialEq, Eq)]
pub struct Secret(String);
impl Secret {
    pub fn new(value: impl Into<String>) -> Self {
        Self(value.into())
    }
    pub fn expose(&self) -> &str {
        &self.0
    }
}
impl fmt::Debug for Secret {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("[REDACTED]")
    }
}

/// Fixed-size transport material; debug output never exposes key bytes.
#[derive(Clone, PartialEq, Eq)]
pub struct TransportKey(pub [u8; 32]);
impl fmt::Debug for TransportKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("[REDACTED]")
    }
}

/// The region a voice endpoint names, taken from its first host label with the
/// trailing digits removed: `croatia1234.discord.gg` is `croatia` and
/// `us-east1234.discord.gg` is `us-east`. A scheme, a port and a path are
/// tolerated because the gateway sends a bare host but a handshake may not. An
/// endpoint with no usable label has no region.
pub fn voice_region(endpoint: &str) -> Option<String> {
    let host = endpoint
        .split_once("://")
        .map_or(endpoint, |(_, rest)| rest)
        .split(['/', '?', '#'])
        .next()
        .unwrap_or_default();
    let host = host.rsplit_once(':').map_or(host, |(head, tail)| {
        if tail.chars().all(|c| c.is_ascii_digit()) {
            head
        } else {
            host
        }
    });
    let label = host.split('.').next().unwrap_or_default();
    let region = label.trim_end_matches(|c: char| c.is_ascii_digit());
    (!region.is_empty()).then(|| region.to_owned())
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Target {
    pub guild: u64,
    pub channel: u64,
    pub user: u64,
    pub stage: bool,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Mode {
    Aes256GcmRtpSize,
    XChaCha20Poly1305RtpSize,
}
impl Mode {
    pub fn select(offered: &[String]) -> Option<Self> {
        if offered.iter().any(|m| m == "aead_aes256_gcm_rtpsize") {
            Some(Self::Aes256GcmRtpSize)
        } else if offered
            .iter()
            .any(|m| m == "aead_xchacha20_poly1305_rtpsize")
        {
            Some(Self::XChaCha20Poly1305RtpSize)
        } else {
            None
        }
    }
}
/// Video signalling learned from the voice socket. It carries no media: no
/// encoder, RTP sender, jitter buffer or decoder exists behind it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct VideoState {
    pub ssrc: u32,
    pub port: u16,
    pub rtcp_port: u16,
    /// Bitrate the server asked for, in the unit it sent. Absent until a sink
    /// wants payload arrives.
    pub sink_wants: Option<u32>,
}
impl VideoState {
    /// A learned SSRC and a nonzero RTP port are what a video sender needs.
    pub fn is_sendable(&self) -> bool {
        self.ssrc != 0 && self.port != 0
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Phase {
    Idle,
    Joining,
    Connecting,
    Discovering,
    Describing,
    Dave,
    Ready,
    Resuming,
    Failed,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Failure {
    Timeout,
    Heartbeat,
    UnsupportedMode,
    Protocol,
    DaveRequired,
    DaveFailed,
    Closed(u16),
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Effect {
    Join {
        generation: u64,
        target: Target,
    },
    Leave {
        guild: u64,
    },
    Open {
        generation: u64,
        socket_epoch: u64,
        endpoint: String,
    },
    Close {
        socket_epoch: u64,
    },
    Identify {
        generation: u64,
        socket_epoch: u64,
        target: Target,
        session: Secret,
        token: Secret,
        /// Ask the server for video. The socket still carries no video media.
        video: bool,
    },
    Resume {
        generation: u64,
        socket_epoch: u64,
        guild: u64,
        session: Secret,
        token: Secret,
        seq_ack: Option<u64>,
    },
    Heartbeat {
        generation: u64,
        socket_epoch: u64,
        nonce: u64,
        seq_ack: Option<u64>,
    },
    Discover {
        generation: u64,
        socket_epoch: u64,
        address: String,
        ssrc: u32,
    },
    SelectProtocol {
        generation: u64,
        socket_epoch: u64,
        mode: Mode,
        address: String,
        port: u16,
    },
    InitDave {
        generation: u64,
        dave_epoch: u64,
        version: u16,
    },
    State(Phase),
    Failed(Failure),
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Input {
    Join(Target),
    Cancel,
    Abort(Failure),
    OwnState {
        generation: u64,
        guild: u64,
        channel: Option<u64>,
        user: u64,
        session: Secret,
    },
    Server {
        generation: u64,
        guild: u64,
        endpoint: String,
        token: Secret,
    },
    Hello {
        generation: u64,
        socket_epoch: u64,
        interval_ms: u64,
    },
    VoiceReady {
        generation: u64,
        socket_epoch: u64,
        ssrc: u32,
        address: String,
        modes: Vec<String>,
    },
    Discovered {
        generation: u64,
        socket_epoch: u64,
        address: String,
        port: u16,
    },
    /// The video SSRC and RTP ports announced by the server.
    Video {
        generation: u64,
        socket_epoch: u64,
        ssrc: u32,
        port: u16,
        rtcp_port: u16,
    },
    /// The video bitrate the server wants the client to send.
    MediaSinkWants {
        generation: u64,
        socket_epoch: u64,
        bitrate: u32,
    },
    Description {
        generation: u64,
        socket_epoch: u64,
        mode: Mode,
        key: TransportKey,
        dave_version: u16,
    },
    DaveReady {
        generation: u64,
        dave_epoch: u64,
    },
    DaveLost {
        generation: u64,
        dave_epoch: u64,
    },
    DaveFailed {
        generation: u64,
        dave_epoch: u64,
    },
    Ack {
        generation: u64,
        socket_epoch: u64,
        nonce: u64,
    },
    Sequence {
        generation: u64,
        socket_epoch: u64,
        seq: u64,
    },
    Disconnected {
        generation: u64,
        socket_epoch: u64,
        resumable: bool,
        code: u16,
    },
    Resumed {
        generation: u64,
        socket_epoch: u64,
    },
    Tick,
}

/// All times are caller-provided monotonic milliseconds. The driver must deliver ticks
/// at or before the next deadline and preserve generation tags for async work.
pub struct VoiceMachine {
    generation: u64,
    phase: Phase,
    target: Option<Target>,
    deadline: Option<u64>,
    timeout: u64,
    session: Option<Secret>,
    server: Option<(String, Secret)>,
    socket: bool,
    socket_epoch: u64,
    dave_epoch: u64,
    dave_version: Option<u16>,
    hello: bool,
    ready: Option<(u32, String, Mode)>,
    mode: Option<Mode>,
    heartbeat: Option<(u64, u64)>,
    pending_ack: Option<u64>,
    nonce: u64,
    seq: Option<u64>,
    last_now: u64,
    video_requested: bool,
    video_ssrc: Option<(u32, u16, u16)>,
    sink_wants: Option<u32>,
}
impl VoiceMachine {
    pub fn new(timeout_ms: u64) -> Self {
        Self::build(timeout_ms, false)
    }
    /// Identify asks for video. Nothing else changes: no video media is sent or
    /// received, and the audio path is untouched.
    pub fn new_with_video(timeout_ms: u64) -> Self {
        Self::build(timeout_ms, true)
    }
    fn build(timeout_ms: u64, video: bool) -> Self {
        assert!(timeout_ms > 0);
        Self {
            generation: 0,
            phase: Phase::Idle,
            target: None,
            deadline: None,
            timeout: timeout_ms,
            session: None,
            server: None,
            socket: false,
            socket_epoch: 0,
            dave_epoch: 0,
            dave_version: None,
            hello: false,
            ready: None,
            mode: None,
            heartbeat: None,
            pending_ack: None,
            nonce: 0,
            seq: None,
            last_now: 0,
            video_requested: video,
            video_ssrc: None,
            sink_wants: None,
        }
    }
    pub fn phase(&self) -> Phase {
        self.phase
    }
    /// Video signalling for the current call. `None` until a video SSRC arrives,
    /// so it is also the readiness signal.
    pub fn video(&self) -> Option<VideoState> {
        self.video_ssrc.map(|(ssrc, port, rtcp_port)| VideoState {
            ssrc,
            port,
            rtcp_port,
            sink_wants: self.sink_wants,
        })
    }
    pub fn next_deadline(&self) -> Option<u64> {
        self.deadline
            .into_iter()
            .chain(self.heartbeat.map(|(_, due)| due))
            .min()
    }
    pub fn generation(&self) -> u64 {
        self.generation
    }
    fn phase_to(&mut self, phase: Phase, now: u64, out: &mut Vec<Effect>) {
        self.phase = phase;
        self.deadline = if matches!(phase, Phase::Idle | Phase::Ready | Phase::Failed) {
            None
        } else {
            Some(now.saturating_add(self.timeout))
        };
        out.push(Effect::State(phase));
    }
    fn clear(&mut self, out: &mut Vec<Effect>, leave: bool) {
        if self.socket {
            out.push(Effect::Close {
                socket_epoch: self.socket_epoch,
            });
        }
        if leave && let Some(t) = self.target {
            out.push(Effect::Leave { guild: t.guild });
        }
        self.target = None;
        self.session = None;
        self.server = None;
        self.socket = false;
        self.hello = false;
        self.ready = None;
        self.mode = None;
        self.dave_version = None;
        self.heartbeat = None;
        self.pending_ack = None;
        self.seq = None;
        self.deadline = None;
        self.video_ssrc = None;
        self.sink_wants = None;
    }
    fn fail(&mut self, why: Failure, out: &mut Vec<Effect>) {
        self.clear(out, true);
        self.phase = Phase::Failed;
        out.push(Effect::Failed(why));
        out.push(Effect::State(Phase::Failed));
    }
    fn connect_if_complete(&mut self, now: u64, out: &mut Vec<Effect>) {
        if self.phase == Phase::Joining && self.session.is_some() && self.server.is_some() {
            let (endpoint, _) = self.server.as_ref().unwrap();
            self.socket = true;
            self.socket_epoch = self
                .socket_epoch
                .checked_add(1)
                .expect("socket epoch exhausted");
            out.push(Effect::Open {
                socket_epoch: self.socket_epoch,
                generation: self.generation,
                endpoint: endpoint.clone(),
            });
            self.phase_to(Phase::Connecting, now, out);
        }
    }
    fn discover_if_complete(&mut self, now: u64, out: &mut Vec<Effect>) {
        if self.phase == Phase::Connecting
            && self.hello
            && let Some((ssrc, address, mode)) = self.ready.take()
        {
            self.mode = Some(mode);
            out.push(Effect::Discover {
                socket_epoch: self.socket_epoch,
                generation: self.generation,
                address,
                ssrc,
            });
            self.phase_to(Phase::Discovering, now, out);
        }
    }
    /// Apply one input. Stale generation-tagged inputs are ignored.
    pub fn step(&mut self, now: u64, input: Input) -> Vec<Effect> {
        let mut out = Vec::new();
        if now < self.last_now {
            self.fail(Failure::Protocol, &mut out);
            return out;
        }
        self.last_now = now;
        if self.deadline.is_some_and(|d| now >= d)
            && !matches!(&input, Input::Join(_) | Input::Cancel)
        {
            self.fail(Failure::Timeout, &mut out);
        }
        match input {
            Input::Abort(reason) => self.fail(reason, &mut out),
            Input::Join(target) => {
                self.clear(&mut out, true);
                self.generation = self
                    .generation
                    .checked_add(1)
                    .expect("generation exhausted");
                self.target = Some(target);
                self.phase_to(Phase::Joining, now, &mut out);
                out.push(Effect::Join {
                    generation: self.generation,
                    target,
                });
            }
            Input::Cancel => {
                self.clear(&mut out, true);
                self.generation = self
                    .generation
                    .checked_add(1)
                    .expect("generation exhausted");
                self.phase_to(Phase::Idle, now, &mut out);
            }
            Input::OwnState {
                generation,
                guild,
                channel,
                user,
                session,
            } if generation == self.generation && self.phase == Phase::Joining => {
                if self.target.is_some_and(|t| {
                    t.guild == guild && t.user == user && channel == Some(t.channel)
                }) {
                    self.session = Some(session);
                    self.connect_if_complete(now, &mut out);
                }
            }
            Input::Server {
                generation,
                guild,
                endpoint,
                token,
            } if generation == self.generation && self.phase == Phase::Joining => {
                if self.target.is_some_and(|t| t.guild == guild)
                    && !endpoint.is_empty()
                    && !token.expose().is_empty()
                {
                    self.server = Some((endpoint, token));
                    self.connect_if_complete(now, &mut out);
                }
            }
            Input::Hello {
                generation,
                socket_epoch,
                interval_ms,
            } if generation == self.generation
                && self.socket
                && socket_epoch == self.socket_epoch
                && matches!(self.phase, Phase::Connecting | Phase::Resuming) =>
            {
                if interval_ms == 0 || self.hello {
                    self.fail(Failure::Protocol, &mut out);
                } else {
                    self.hello = true;
                    self.heartbeat = Some((interval_ms, now.saturating_add(interval_ms)));
                    let t = self.target.unwrap();
                    let session = self.session.clone().unwrap();
                    let token = self.server.as_ref().unwrap().1.clone();
                    if self.phase == Phase::Resuming {
                        out.push(Effect::Resume {
                            socket_epoch,
                            generation,
                            guild: t.guild,
                            seq_ack: self.seq,
                            session,
                            token,
                        });
                    } else {
                        out.push(Effect::Identify {
                            socket_epoch,
                            generation,
                            target: t,
                            session,
                            token,
                            video: self.video_requested,
                        });
                        self.discover_if_complete(now, &mut out);
                    }
                }
            }
            Input::VoiceReady {
                generation,
                socket_epoch,
                ssrc,
                address,
                modes,
            } if generation == self.generation
                && self.socket
                && socket_epoch == self.socket_epoch
                && self.phase == Phase::Connecting =>
            {
                if self.ready.is_some() {
                    self.fail(Failure::Protocol, &mut out);
                } else if let Some(mode) = Mode::select(&modes) {
                    self.ready = Some((ssrc, address, mode));
                    self.discover_if_complete(now, &mut out);
                } else {
                    self.fail(Failure::UnsupportedMode, &mut out);
                }
            }
            Input::Video {
                generation,
                socket_epoch,
                ssrc,
                port,
                rtcp_port,
            } if generation == self.generation
                && self.socket
                && socket_epoch == self.socket_epoch =>
            {
                self.video_ssrc = Some((ssrc, port, rtcp_port));
            }
            Input::MediaSinkWants {
                generation,
                socket_epoch,
                bitrate,
            } if generation == self.generation
                && self.socket
                && socket_epoch == self.socket_epoch =>
            {
                self.sink_wants = Some(bitrate);
            }
            Input::Discovered {
                generation,
                socket_epoch,
                address,
                port,
            } if generation == self.generation
                && self.socket
                && socket_epoch == self.socket_epoch
                && self.phase == Phase::Discovering =>
            {
                out.push(Effect::SelectProtocol {
                    socket_epoch,
                    generation,
                    mode: self.mode.unwrap(),
                    address,
                    port,
                });
                self.phase_to(Phase::Describing, now, &mut out);
            }
            Input::Description {
                generation,
                socket_epoch,
                mode,
                key: _,
                dave_version,
            } if generation == self.generation
                && self.socket
                && socket_epoch == self.socket_epoch
                && self.phase == Phase::Describing =>
            {
                if Some(mode) != self.mode {
                    self.fail(Failure::Protocol, &mut out);
                } else if !self.target.unwrap().stage && dave_version == 0 {
                    self.fail(Failure::DaveRequired, &mut out);
                } else if dave_version > 0 {
                    self.dave_version = Some(dave_version);
                    self.dave_epoch = self
                        .dave_epoch
                        .checked_add(1)
                        .expect("DAVE epoch exhausted");
                    out.push(Effect::InitDave {
                        dave_epoch: self.dave_epoch,
                        generation,
                        version: dave_version,
                    });
                    self.phase_to(Phase::Dave, now, &mut out);
                } else {
                    self.phase_to(Phase::Ready, now, &mut out);
                }
            }
            Input::DaveReady {
                generation,
                dave_epoch,
            } if generation == self.generation
                && dave_epoch == self.dave_epoch
                && self.phase == Phase::Dave =>
            {
                self.phase_to(Phase::Ready, now, &mut out)
            }
            Input::DaveLost {
                generation,
                dave_epoch,
            } if generation == self.generation
                && dave_epoch == self.dave_epoch
                && self.dave_version.is_some()
                && matches!(self.phase, Phase::Ready | Phase::Dave | Phase::Resuming) =>
            {
                if self.phase == Phase::Resuming {
                    self.fail(Failure::DaveFailed, &mut out);
                } else {
                    self.dave_epoch = self
                        .dave_epoch
                        .checked_add(1)
                        .expect("DAVE epoch exhausted");
                    out.push(Effect::InitDave {
                        generation,
                        dave_epoch: self.dave_epoch,
                        version: self.dave_version.unwrap(),
                    });
                    self.phase_to(Phase::Dave, now, &mut out);
                }
            }
            Input::DaveFailed {
                generation,
                dave_epoch,
            } if generation == self.generation
                && dave_epoch == self.dave_epoch
                && self.dave_version.is_some() =>
            {
                self.fail(Failure::DaveFailed, &mut out)
            }
            Input::Ack {
                generation,
                socket_epoch,
                nonce,
            } if generation == self.generation
                && self.socket
                && socket_epoch == self.socket_epoch =>
            {
                if self.pending_ack == Some(nonce) {
                    self.pending_ack = None;
                }
            }
            Input::Sequence {
                generation,
                socket_epoch,
                seq,
            } if generation == self.generation
                && self.socket
                && socket_epoch == self.socket_epoch =>
            {
                self.seq = Some(seq);
            }
            Input::Disconnected {
                generation,
                socket_epoch,
                resumable,
                code,
            } if generation == self.generation
                && self.socket
                && socket_epoch == self.socket_epoch =>
            {
                out.push(Effect::Close {
                    socket_epoch: self.socket_epoch,
                });
                self.socket = false;
                self.heartbeat = None;
                self.pending_ack = None;
                self.hello = false;
                if resumable && self.phase == Phase::Ready && code != 4017 {
                    self.socket = true;
                    self.socket_epoch = self
                        .socket_epoch
                        .checked_add(1)
                        .expect("socket epoch exhausted");
                    out.push(Effect::Open {
                        socket_epoch: self.socket_epoch,
                        generation,
                        endpoint: self.server.as_ref().unwrap().0.clone(),
                    });
                    self.phase_to(Phase::Resuming, now, &mut out);
                } else {
                    self.fail(Failure::Closed(code), &mut out);
                }
            }
            Input::Resumed {
                generation,
                socket_epoch,
            } if generation == self.generation
                && self.socket
                && socket_epoch == self.socket_epoch
                && self.phase == Phase::Resuming
                && self.hello =>
            {
                self.phase_to(Phase::Ready, now, &mut out)
            }
            Input::Tick => {
                if let Some((interval, due)) = self.heartbeat
                    && now >= due
                {
                    if self.pending_ack.is_some() {
                        self.fail(Failure::Heartbeat, &mut out);
                    } else if let Some(nonce) = self.nonce.checked_add(1) {
                        self.nonce = nonce;
                        self.pending_ack = Some(nonce);
                        self.heartbeat = Some((interval, now.saturating_add(interval)));
                        out.push(Effect::Heartbeat {
                            socket_epoch: self.socket_epoch,
                            generation: self.generation,
                            nonce,
                            seq_ack: self.seq,
                        });
                    } else {
                        self.fail(Failure::Protocol, &mut out);
                    }
                }
            }
            _ => {}
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn a_voice_endpoint_names_its_region() {
        assert_eq!(
            voice_region("croatia1234.discord.gg").as_deref(),
            Some("croatia")
        );
        assert_eq!(
            voice_region("us-east1234.discord.gg").as_deref(),
            Some("us-east")
        );
        assert_eq!(
            voice_region("sydney9.discord.media").as_deref(),
            Some("sydney")
        );
        // A scheme, a port and a path are tolerated.
        assert_eq!(
            voice_region("wss://rotterdam42.discord.gg:443/voice").as_deref(),
            Some("rotterdam")
        );
        // A label that is all digits has no region, and neither has an empty host.
        assert_eq!(voice_region("1234.discord.gg"), None);
        assert_eq!(voice_region(""), None);
        assert_eq!(voice_region("://"), None);
        // A host with no digits keeps its whole label.
        assert_eq!(voice_region("example").as_deref(), Some("example"));
    }
    fn target(stage: bool) -> Target {
        Target {
            guild: 1,
            channel: 2,
            user: 3,
            stage,
        }
    }
    fn state(generation: u64) -> Input {
        Input::OwnState {
            generation,
            guild: 1,
            channel: Some(2),
            user: 3,
            session: Secret::new("session"),
        }
    }
    fn server(generation: u64, token: &str) -> Input {
        Input::Server {
            generation,
            guild: 1,
            endpoint: "example".into(),
            token: Secret::new(token),
        }
    }
    fn hello(generation: u64) -> Input {
        Input::Hello {
            generation,
            socket_epoch: generation,
            interval_ms: 10,
        }
    }
    fn ready(generation: u64) -> Input {
        Input::VoiceReady {
            generation,
            socket_epoch: generation,
            ssrc: 42,
            address: "example".into(),
            modes: vec![
                "aead_xchacha20_poly1305_rtpsize".into(),
                "aead_aes256_gcm_rtpsize".into(),
            ],
        }
    }
    fn joining(stage: bool) -> VoiceMachine {
        let mut m = VoiceMachine::new(100);
        m.step(0, Input::Join(target(stage)));
        m
    }
    fn connecting(stage: bool) -> VoiceMachine {
        let mut m = joining(stage);
        m.step(1, state(1));
        m.step(2, server(1, "token"));
        m
    }
    fn video_connecting() -> VoiceMachine {
        let mut m = VoiceMachine::new_with_video(100);
        m.step(0, Input::Join(target(false)));
        m.step(1, state(1));
        m.step(2, server(1, "token"));
        m
    }
    fn describing(stage: bool) -> VoiceMachine {
        let mut m = connecting(stage);
        m.step(3, hello(1));
        m.step(4, ready(1));
        m.step(
            5,
            Input::Discovered {
                generation: 1,
                socket_epoch: 1,
                address: "127.0.0.1".into(),
                port: 123,
            },
        );
        m
    }
    fn description(version: u16) -> Input {
        Input::Description {
            generation: 1,
            socket_epoch: 1,
            mode: Mode::Aes256GcmRtpSize,
            key: TransportKey(*b"01234567890123456789012345678901"),
            dave_version: version,
        }
    }
    #[test]
    fn explicit_replacement_and_cancel_do_not_emit_old_timeout() {
        let mut m = joining(false);
        let replacement = m.step(100, Input::Join(target(false)));
        assert!(
            !replacement
                .iter()
                .any(|event| matches!(event, Effect::Failed(_)))
        );
        assert_eq!(m.phase(), Phase::Joining);
        assert_eq!(m.generation(), 2);
        assert_eq!(m.next_deadline(), Some(200));
        let cancelled = m.step(200, Input::Cancel);
        assert!(
            !cancelled
                .iter()
                .any(|event| matches!(event, Effect::Failed(_)))
        );
        assert_eq!(m.phase(), Phase::Idle);
        assert_eq!(m.next_deadline(), None);
    }
    #[test]
    fn event_orders_and_filtering() {
        for reverse in [false, true] {
            let mut m = joining(false);
            m.step(
                1,
                Input::OwnState {
                    generation: 1,
                    guild: 1,
                    channel: Some(2),
                    user: 99,
                    session: Secret::new("wrong"),
                },
            );
            let (a, b) = if reverse {
                (server(1, "token"), state(1))
            } else {
                (state(1), server(1, "token"))
            };
            assert!(
                !m.step(2, a)
                    .iter()
                    .any(|e| matches!(e, Effect::Open { .. }))
            );
            assert!(
                m.step(3, b)
                    .iter()
                    .any(|e| matches!(e, Effect::Open { .. }))
            );
            let (a, b) = if reverse {
                (ready(1), hello(1))
            } else {
                (hello(1), ready(1))
            };
            m.step(4, a);
            let effects = m.step(5, b);
            assert!(effects.iter().any(|e| matches!(e, Effect::Discover { .. })));
            assert_eq!(m.phase(), Phase::Discovering);
        }
    }
    #[test]
    fn cancel_and_move_reject_old_work_and_use_fresh_token() {
        let mut m = connecting(false);
        let effects = m.step(3, Input::Join(target(false)));
        assert!(effects.contains(&Effect::Close { socket_epoch: 1 }));
        assert!(effects.contains(&Effect::Leave { guild: 1 }));
        m.step(4, state(1));
        m.step(4, server(1, "old"));
        assert_eq!(m.phase(), Phase::Joining);
        m.step(5, server(2, "new"));
        m.step(6, state(2));
        let effects = m.step(7, hello(2));
        assert!(
            effects
                .iter()
                .any(|e| matches!(e, Effect::Identify { token, .. } if token.expose() == "new"))
        );
        m.step(8, Input::Cancel);
        m.step(9, ready(2));
        assert_eq!(m.phase(), Phase::Idle);
    }
    #[test]
    fn timeout_and_heartbeat_ack() {
        let mut m = joining(false);
        m.step(1, state(1));
        assert!(
            m.step(100, Input::Tick)
                .contains(&Effect::Failed(Failure::Timeout))
        );
        let mut m = describing(true);
        m.step(6, description(0));
        m.step(
            7,
            Input::Sequence {
                generation: 1,
                socket_epoch: 1,
                seq: 7,
            },
        );
        assert!(m.step(13, Input::Tick).contains(&Effect::Heartbeat {
            socket_epoch: 1,
            generation: 1,
            nonce: 1,
            seq_ack: Some(7)
        }));
        m.step(
            14,
            Input::Ack {
                generation: 1,
                socket_epoch: 1,
                nonce: 9,
            },
        );
        assert!(
            m.step(23, Input::Tick)
                .contains(&Effect::Failed(Failure::Heartbeat))
        );
        let mut m = describing(true);
        m.step(6, description(0));
        m.step(13, Input::Tick);
        m.step(
            14,
            Input::Ack {
                generation: 1,
                socket_epoch: 1,
                nonce: 1,
            },
        );
        assert!(
            m.step(23, Input::Tick)
                .iter()
                .any(|e| matches!(e, Effect::Heartbeat { nonce: 2, .. }))
        );
    }
    #[test]
    fn modes_dave_and_description_gate() {
        let mut m = connecting(false);
        m.step(3, hello(1));
        let effects = m.step(
            4,
            Input::VoiceReady {
                generation: 1,
                socket_epoch: 1,
                ssrc: 1,
                address: "x".into(),
                modes: vec!["xsalsa20_poly1305".into()],
            },
        );
        assert!(effects.contains(&Effect::Failed(Failure::UnsupportedMode)));
        let mut m = describing(false);
        assert!(
            m.step(6, description(0))
                .contains(&Effect::Failed(Failure::DaveRequired))
        );
        let mut m = describing(false);
        m.step(6, description(1));
        assert_eq!(m.phase(), Phase::Dave);
        m.step(
            7,
            Input::DaveReady {
                generation: 0,
                dave_epoch: 1,
            },
        );
        assert_eq!(m.phase(), Phase::Dave);
        m.step(
            8,
            Input::DaveReady {
                generation: 1,
                dave_epoch: 1,
            },
        );
        assert_eq!(m.phase(), Phase::Ready);
        let mut m = describing(false);
        m.step(
            6,
            Input::Description {
                generation: 1,
                socket_epoch: 1,
                mode: Mode::XChaCha20Poly1305RtpSize,
                key: TransportKey(*b"01234567890123456789012345678901"),
                dave_version: 1,
            },
        );
        assert_eq!(m.phase(), Phase::Failed);
    }
    #[test]
    fn resume_and_shutdown_do_not_repeat_selection() {
        let mut m = describing(false);
        m.step(6, description(1));
        m.step(
            7,
            Input::DaveReady {
                generation: 1,
                dave_epoch: 1,
            },
        );
        for seq in [u16::MAX as u64, 0] {
            m.step(
                7,
                Input::Sequence {
                    generation: 1,
                    socket_epoch: 1,
                    seq,
                },
            );
        }
        let e = m.step(
            8,
            Input::Disconnected {
                generation: 1,
                socket_epoch: 1,
                resumable: true,
                code: 1006,
            },
        );
        assert!(e.contains(&Effect::Close { socket_epoch: 1 }));
        assert_eq!(m.phase(), Phase::Resuming);
        let e = m.step(
            9,
            Input::Hello {
                generation: 1,
                socket_epoch: 2,
                interval_ms: 10,
            },
        );
        assert!(e.iter().any(|x| matches!(
            x,
            Effect::Resume {
                seq_ack: Some(0),
                ..
            }
        )));
        let e = m.step(
            10,
            Input::Resumed {
                generation: 1,
                socket_epoch: 2,
            },
        );
        assert!(!e.iter().any(|x| matches!(x, Effect::SelectProtocol { .. })));
        assert_eq!(m.phase(), Phase::Ready);
        let e = m.step(
            11,
            Input::Disconnected {
                generation: 1,
                socket_epoch: 2,
                resumable: true,
                code: 4017,
            },
        );
        assert!(e.contains(&Effect::Failed(Failure::Closed(4017))));
        assert!(e.contains(&Effect::Leave { guild: 1 }));
    }
    #[test]
    fn closed_socket_callbacks_cannot_change_resumed_session() {
        let mut m = describing(true);
        m.step(6, description(0));
        m.step(
            7,
            Input::Disconnected {
                generation: 1,
                socket_epoch: 1,
                resumable: true,
                code: 1006,
            },
        );
        assert!(m.step(8, hello(1)).is_empty());
        assert!(m.step(8, ready(1)).is_empty());
        assert!(
            m.step(
                8,
                Input::Disconnected {
                    generation: 1,
                    socket_epoch: 1,
                    resumable: false,
                    code: 4000
                }
            )
            .is_empty()
        );
        assert_eq!(m.phase(), Phase::Resuming);
        m.step(
            9,
            Input::Hello {
                generation: 1,
                socket_epoch: 2,
                interval_ms: 10,
            },
        );
        m.step(
            10,
            Input::Resumed {
                generation: 1,
                socket_epoch: 2,
            },
        );
        m.step(19, Input::Tick);
        assert!(
            m.step(
                20,
                Input::Ack {
                    generation: 1,
                    socket_epoch: 1,
                    nonce: 1
                }
            )
            .is_empty()
        );
        assert!(
            m.step(29, Input::Tick)
                .contains(&Effect::Failed(Failure::Heartbeat))
        );
    }
    #[test]
    fn dave_loss_rekeys_and_fences_old_signals() {
        let mut m = describing(false);
        m.step(6, description(1));
        m.step(
            7,
            Input::DaveReady {
                generation: 1,
                dave_epoch: 1,
            },
        );
        let effects = m.step(
            8,
            Input::DaveLost {
                generation: 1,
                dave_epoch: 1,
            },
        );
        assert!(effects.contains(&Effect::InitDave {
            generation: 1,
            dave_epoch: 2,
            version: 1
        }));
        assert_eq!(m.phase(), Phase::Dave);
        m.step(
            9,
            Input::DaveReady {
                generation: 1,
                dave_epoch: 1,
            },
        );
        m.step(
            9,
            Input::DaveFailed {
                generation: 1,
                dave_epoch: 1,
            },
        );
        assert_eq!(m.phase(), Phase::Dave);
        m.step(
            10,
            Input::DaveReady {
                generation: 1,
                dave_epoch: 2,
            },
        );
        assert_eq!(m.phase(), Phase::Ready);
        m.step(
            11,
            Input::DaveLost {
                generation: 1,
                dave_epoch: 2,
            },
        );
        m.step(
            111,
            Input::DaveReady {
                generation: 1,
                dave_epoch: 3,
            },
        );
        assert_eq!(m.phase(), Phase::Failed);
        m.step(
            112,
            Input::DaveReady {
                generation: 1,
                dave_epoch: 3,
            },
        );
        assert_eq!(m.phase(), Phase::Failed);
        let mut m = describing(false);
        m.step(6, description(1));
        m.step(7, Input::Cancel);
        m.step(
            8,
            Input::DaveReady {
                generation: 1,
                dave_epoch: 1,
            },
        );
        assert_eq!(m.phase(), Phase::Idle);
    }
    #[test]
    fn dave_failure_closes_and_leaves() {
        let mut m = describing(false);
        m.step(6, description(1));
        let e = m.step(
            7,
            Input::DaveFailed {
                generation: 1,
                dave_epoch: 1,
            },
        );
        assert!(e.contains(&Effect::Failed(Failure::DaveFailed)));
        assert!(e.contains(&Effect::Leave { guild: 1 }));
    }
    #[test]
    fn identify_requests_video_only_when_configured() {
        let mut m = video_connecting();
        assert!(
            m.step(3, hello(1))
                .iter()
                .any(|e| matches!(e, Effect::Identify { video: true, .. }))
        );
        let mut m = connecting(false);
        assert!(
            m.step(3, hello(1))
                .iter()
                .any(|e| matches!(e, Effect::Identify { video: false, .. }))
        );
    }
    #[test]
    fn video_opcodes_learn_ssrc_ports_and_sink_wants() {
        let mut m = connecting(false);
        assert_eq!(m.video(), None);
        // A bitrate without an SSRC is not readiness.
        m.step(
            3,
            Input::MediaSinkWants {
                generation: 1,
                socket_epoch: 1,
                bitrate: 2500,
            },
        );
        assert_eq!(m.video(), None);
        m.step(
            4,
            Input::Video {
                generation: 1,
                socket_epoch: 1,
                ssrc: 77,
                port: 50000,
                rtcp_port: 50001,
            },
        );
        let learned = Some(VideoState {
            ssrc: 77,
            port: 50000,
            rtcp_port: 50001,
            sink_wants: Some(2500),
        });
        assert_eq!(m.video(), learned);
        // Stale generation, stale epoch and a closed socket cannot change it.
        for input in [
            Input::Video {
                generation: 2,
                socket_epoch: 1,
                ssrc: 88,
                port: 1,
                rtcp_port: 2,
            },
            Input::Video {
                generation: 1,
                socket_epoch: 9,
                ssrc: 88,
                port: 1,
                rtcp_port: 2,
            },
            Input::MediaSinkWants {
                generation: 1,
                socket_epoch: 9,
                bitrate: 1,
            },
        ] {
            m.step(5, input);
        }
        assert_eq!(m.video(), learned);
        // Leaving the call drops the learned signalling.
        m.step(6, Input::Cancel);
        assert_eq!(m.video(), None);
    }
    #[test]
    fn secret_debug_is_redacted() {
        assert!(!format!("{:?}", server(1, "private-token")).contains("private-token"));
    }
    #[test]
    fn video_state_is_sendable_only_with_an_ssrc_and_a_port() {
        let state = |ssrc, port| VideoState {
            ssrc,
            port,
            rtcp_port: 0,
            sink_wants: None,
        };
        assert!(state(77, 50_000).is_sendable());
        assert!(!state(0, 50_000).is_sendable());
        assert!(!state(77, 0).is_sendable());
        assert!(!state(0, 0).is_sendable());
    }
}
