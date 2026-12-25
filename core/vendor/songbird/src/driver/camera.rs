//! PaneCord's H.264 camera extension to the existing Discord voice connection.
use super::{crypto::Cipher, tasks::message::WsMessage, CryptoState};
use crate::constants::STEREO_FRAME_SIZE;
use discortp::{rtcp::report::MutableReceiverReportPacket, rtp::MutableRtpPacket};
use flume::WeakSender;
use serde_json::{json, Value};
use std::{
    collections::{HashMap, VecDeque},
    net::UdpSocket,
    sync::{
        atomic::{AtomicBool, AtomicU16, AtomicU64, Ordering},
        Arc, Mutex, RwLock,
    },
};

/// The offered H.264 media payload type (RFC 6184).
pub const H264_PAYLOAD_TYPE: u8 = 101;
const H264_RTX_PAYLOAD_TYPE: u8 = 102;
/// The offered H.265 media payload type (RFC 7798): receive-only, advertised
/// only when the client can hardware-decode HEVC.
pub const H265_PAYLOAD_TYPE: u8 = 103;
const H265_RTX_PAYLOAD_TYPE: u8 = 104;

/// The codec an incoming RTP payload belongs to, from the payload type this
/// client advertised in SelectProtocol. Incoming packets are routed by this,
/// never by the session's outgoing `video_codec`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CameraCodec {
    /// H.264 (RFC 6184), payload type 101.
    H264,
    /// H.265 (RFC 7798), payload type 103.
    H265,
}

impl CameraCodec {
    /// `(codec, is_rtx)` for an advertised primary or RTX payload type.
    fn from_payload(payload_type: u8) -> Option<(Self, bool)> {
        match payload_type {
            H264_PAYLOAD_TYPE => Some((Self::H264, false)),
            H264_RTX_PAYLOAD_TYPE => Some((Self::H264, true)),
            H265_PAYLOAD_TYPE => Some((Self::H265, false)),
            H265_RTX_PAYLOAD_TYPE => Some((Self::H265, true)),
            _ => None,
        }
    }

    /// The advertised primary payload type for this codec.
    pub fn payload_type(self) -> u8 {
        match self {
            Self::H264 => H264_PAYLOAD_TYPE,
            Self::H265 => H265_PAYLOAD_TYPE,
        }
    }

    /// The signalling name of this codec, as advertised in the codec list.
    pub fn name(self) -> &'static str {
        match self {
            Self::H264 => "H264",
            Self::H265 => "H265",
        }
    }
}
/// Video codecs a sender or the server may name, with what this client can do with them.
/// Only codecs with a capability are offered in SelectProtocol.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SignalledCodec {
    /// H.264, the preferred codec: sent and received.
    H264,
    /// H.265, received when the client decodes it in hardware.
    H265,
    /// VP8, recognised but neither sent nor received.
    Vp8,
    /// VP9, recognised but neither sent nor received.
    Vp9,
    /// AV1, recognised but neither sent nor received.
    Av1,
}

impl SignalledCodec {
    /// The codec a signalling payload names, in any case.
    pub fn from_name(name: &str) -> Option<Self> {
        [Self::H264, Self::H265, Self::Vp8, Self::Vp9, Self::Av1]
            .into_iter()
            .zip(["H264", "H265", "VP8", "VP9", "AV1"])
            .find_map(|(codec, known)| name.eq_ignore_ascii_case(known).then_some(codec))
    }

    /// Whether this client can send the codec.
    pub fn encodes(self) -> bool {
        self == Self::H264
    }

    /// Whether this client can receive the codec.
    pub fn decodes(self, hevc: bool) -> bool {
        self == Self::H264 || (self == Self::H265 && hevc)
    }
}

/// The payload type Discord audio is carried in.
const OPUS_PAYLOAD_TYPE: u8 = 120;
const MAX_FEEDBACK: usize = 32;
const MAX_SOURCES: usize = 64;
const MAX_PACKETS: usize = 512;
const MAX_SCREEN_AUDIO_SAMPLES: usize = 5 * STEREO_FRAME_SIZE;
static NEXT_SCREEN_AUDIO_EPOCH: AtomicU64 = AtomicU64::new(1);

/// A transport-authenticated camera packet associated with a voice gateway user.
pub struct CameraPacket {
    /// Discord user ID announced for this stream.
    pub user: u64,
    /// Primary video SSRC, including for a repaired RTX packet.
    pub ssrc: u32,
    /// Sequence number in the primary stream.
    pub sequence: u16,
    /// Timestamp shared by the packets of this access unit.
    pub timestamp: u32,
    /// True for the last packet of the access unit.
    pub marker: bool,
    /// The codec this packet's payload type advertised, after any RTX restore.
    pub codec: CameraCodec,
    /// RTP payload. The access unit is still encrypted by DAVE.
    pub payload: Vec<u8>,
}

/// The upper bound an outgoing video stream announces in its `streams` entry.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct VideoQuality {
    /// Largest encoded width in pixels.
    pub width: u32,
    /// Largest encoded height in pixels.
    pub height: u32,
    /// Largest frame rate.
    pub framerate: u32,
    /// Target bitrate in bits per second.
    pub bitrate: u32,
}

impl VideoQuality {
    /// The camera's fixed 720p30 profile.
    pub const CAMERA: Self = Self {
        width: 1280,
        height: 720,
        framerate: 30,
        bitrate: 2_500_000,
    };
    /// The Go Live profile used when the sender chose none.
    pub const SCREEN: Self = Self {
        width: 1920,
        height: 1080,
        framerate: 15,
        bitrate: 4_000_000,
    };
}

/// A call's current camera connection.
#[derive(Default)]
pub struct Camera {
    active: Mutex<Option<Arc<CameraMedia>>>,
    closed: AtomicBool,
    screen: Option<bool>,
    quality: Option<VideoQuality>,
    hevc_receive: bool,
}

impl Camera {
    /// Configure an independent Go Live voice connection. Viewers do not request an outgoing SSRC.
    pub fn screen(publish: bool) -> Self {
        Self {
            screen: Some(publish),
            ..Self::default()
        }
    }

    /// A Go Live connection that announces `quality` instead of the default screen profile.
    pub fn screen_with_quality(publish: bool, quality: Option<VideoQuality>) -> Self {
        Self {
            screen: Some(publish),
            quality,
            ..Self::default()
        }
    }

    pub(crate) fn screen_mode(&self) -> Option<bool> {
        self.screen
    }

    /// Offer receive-only H.265 alongside H.264. Set only when the app can
    /// hardware-decode HEVC; sending stays H.264 either way.
    pub fn with_hevc_receive(mut self, enabled: bool) -> Self {
        self.hevc_receive = enabled;
        self
    }

    pub(crate) fn hevc_receive(&self) -> bool {
        self.hevc_receive
    }

    /// The bound the outgoing stream announces.
    pub fn video_quality(&self) -> VideoQuality {
        self.quality.unwrap_or(if self.screen.is_some() {
            VideoQuality::SCREEN
        } else {
            VideoQuality::CAMERA
        })
    }

    pub(crate) fn attach(&self, media: Arc<CameraMedia>) {
        let mut active = self.active.lock().unwrap();
        if self.closed.load(Ordering::Acquire) {
            media.close();
            return;
        }
        if let Some(old) = active.as_ref() {
            old.close();
            media.announcing.store(old.announcing(), Ordering::Release);
        }
        *active = Some(media);
    }

    /// The current connection. Held handles become inactive when replaced.
    pub fn connection(&self) -> Option<Arc<CameraMedia>> {
        self.active.lock().unwrap().clone()
    }

    /// The current Go Live publisher's PCM epoch, after DAVE and signaling are ready.
    /// Capture must attach this epoch to PCM before handing it to the publisher.
    pub fn screen_audio_epoch(&self) -> Option<u64> {
        self.connection()?.screen_audio_epoch()
    }

    /// Queue 48 kHz stereo interleaved PCM sampled in the supplied publisher epoch.
    /// Returns false for empty or misaligned PCM, an inactive epoch, or contention.
    /// The queue retains at most the newest 100 ms of audio.
    pub fn enqueue_screen_audio(&self, epoch: u64, samples: &[i16]) -> bool {
        let media = self.active.try_lock().ok().and_then(|active| active.clone());
        media
            .is_some_and(|media| media.enqueue_screen_audio(epoch, samples))
    }

    /// Stop sending and receiving immediately.
    pub fn close(&self) {
        let mut active = self.active.lock().unwrap();
        self.closed.store(true, Ordering::Release);
        if let Some(media) = active.take() {
            media.close();
        }
    }
}

#[derive(Default)]
struct Signal {
    audio: u32,
    video: u32,
    rtx: u32,
    h264: bool,
    h265: bool,
    sources: HashMap<u32, (u64, u32)>,
    repairs: HashMap<u32, u32>,
    packets: VecDeque<CameraPacket>,
    receive_generation: u64,
    feedback: VecDeque<Vec<u8>>,
}

struct ScreenAudio {
    epoch: Option<u64>,
    samples: VecDeque<i16>,
}

impl ScreenAudio {
    fn new() -> Self {
        Self {
            epoch: None,
            samples: VecDeque::with_capacity(MAX_SCREEN_AUDIO_SAMPLES),
        }
    }

    fn enable(&mut self) {
        self.epoch
            .get_or_insert_with(|| NEXT_SCREEN_AUDIO_EPOCH.fetch_add(1, Ordering::Relaxed));
    }

    fn invalidate(&mut self) {
        self.epoch = None;
        self.samples.clear();
    }

    fn enqueue(&mut self, epoch: u64, samples: &[i16]) -> bool {
        if self.epoch != Some(epoch) || samples.is_empty() || samples.len() % 2 != 0 {
            return false;
        }
        let samples = &samples[samples.len().saturating_sub(MAX_SCREEN_AUDIO_SAMPLES)..];
        let excess = (self.samples.len() + samples.len()).saturating_sub(MAX_SCREEN_AUDIO_SAMPLES);
        self.samples.drain(..excess);
        self.samples.extend(samples);
        true
    }

    fn take_frame(&mut self) -> Option<(u64, [i16; STEREO_FRAME_SIZE])> {
        let epoch = self.epoch?;
        if self.samples.len() < STEREO_FRAME_SIZE {
            return None;
        }
        let mut frame = [0; STEREO_FRAME_SIZE];
        for (sample, queued) in frame.iter_mut().zip(self.samples.drain(..STEREO_FRAME_SIZE)) {
            *sample = queued;
        }
        Some((epoch, frame))
    }
}

pub(crate) struct CameraTransport {
    pub socket: UdpSocket,
    pub cipher: Cipher,
    pub nonce: Arc<Mutex<CryptoState>>,
    pub dave: Arc<RwLock<Option<davey::DaveSession>>>,
    pub version: Arc<AtomicU16>,
    pub ws: WeakSender<WsMessage>,
}

/// Camera transport sharing the voice socket, cipher counters and DAVE group.
#[derive(Default)]
pub struct CameraMedia {
    signal: Mutex<Signal>,
    transport: std::sync::OnceLock<CameraTransport>,
    active: AtomicBool,
    paused: AtomicBool,
    transitioning: AtomicBool,
    announcing: AtomicBool,
    published: AtomicBool,
    screen: Option<bool>,
    screen_audio: Option<Mutex<ScreenAudio>>,
    quality: Option<VideoQuality>,
    hevc_receive: bool,
    stats: Mutex<ConnectionStats>,
}

/// What the voice connection reports about itself, for a connection-info panel.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ConnectionStats {
    /// Round trip of the last acknowledged voice gateway heartbeat, in milliseconds.
    pub gateway_rtt_ms: Option<u32>,
    /// The transport encryption mode Discord selected, e.g. `aead_aes256_gcm_rtpsize`.
    pub encryption_mode: Option<String>,
    /// The negotiated DAVE protocol version; zero when end-to-end encryption is off.
    pub dave_protocol: u16,
    /// The negotiated DAVE state is ready to report as end-to-end encrypted:
    /// a protocol is negotiated *and* the current MLS group has a privacy
    /// code. False while negotiating and through a group gap, so no stale
    /// code from the previous group is ever presented as current.
    pub dave_ready: bool,
    /// The DAVE voice privacy code of the current MLS group, when one is established.
    pub privacy_code: Option<String>,
}

impl std::fmt::Debug for CameraMedia {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("CameraMedia").finish_non_exhaustive()
    }
}

impl CameraMedia {
    pub(crate) fn new(screen: Option<bool>) -> Self {
        Self {
            screen,
            announcing: AtomicBool::new(screen == Some(true)),
            screen_audio: (screen == Some(true)).then(|| Mutex::new(ScreenAudio::new())),
            ..Self::default()
        }
    }

    /// A snapshot of the connection facts recorded so far.
    pub fn stats(&self) -> ConnectionStats {
        self.stats.lock().unwrap().clone()
    }

    pub(crate) fn record_heartbeat_rtt(&self, rtt: std::time::Duration) {
        let millis = u32::try_from(rtt.as_millis()).unwrap_or(u32::MAX);
        self.stats.lock().unwrap().gateway_rtt_ms = Some(millis);
    }

    pub(crate) fn record_encryption_mode(&self, mode: &str) {
        self.stats.lock().unwrap().encryption_mode = Some(mode.to_owned());
    }

    pub(crate) fn record_dave(&self, protocol: u16, privacy_code: Option<&str>) {
        let mut stats = self.stats.lock().unwrap();
        stats.dave_protocol = protocol;
        stats.dave_ready = protocol != 0 && privacy_code.is_some();
        stats.privacy_code = if stats.dave_ready {
            privacy_code.map(str::to_owned)
        } else {
            None
        };
    }

    /// Drops every DAVE fact at once, for the moment the group changes or
    /// the protocol goes away: the previous group's code must vanish from
    /// the reported stats immediately, not at the next heartbeat ACK.
    pub(crate) fn clear_dave(&self) {
        let mut stats = self.stats.lock().unwrap();
        stats.dave_protocol = 0;
        stats.dave_ready = false;
        stats.privacy_code = None;
    }

    pub(crate) fn with_quality(mut self, quality: VideoQuality) -> Self {
        self.quality = Some(quality);
        self
    }

    pub(crate) fn with_hevc_receive(mut self, enabled: bool) -> Self {
        self.hevc_receive = enabled;
        self
    }

    pub(crate) fn hevc_receive(&self) -> bool {
        self.hevc_receive
    }

    fn quality(&self) -> VideoQuality {
        self.quality.unwrap_or(if self.screen.is_some() {
            VideoQuality::SCREEN
        } else {
            VideoQuality::CAMERA
        })
    }

    pub(crate) fn publishes_screen(&self) -> bool {
        self.screen_audio.is_some()
    }

    pub(crate) fn screen_audio_epoch(&self) -> Option<u64> {
        self.screen_audio.as_ref()?.lock().unwrap().epoch
    }

    fn enqueue_screen_audio(&self, epoch: u64, samples: &[i16]) -> bool {
        self.screen_audio
            .as_ref()
            .and_then(|audio| audio.try_lock().ok())
            .is_some_and(|mut audio| audio.enqueue(epoch, samples))
    }

    pub(crate) fn take_screen_audio(&self) -> Option<(u64, [i16; STEREO_FRAME_SIZE])> {
        self.screen_audio.as_ref()?.lock().unwrap().take_frame()
    }

    pub(crate) fn send_screen_audio(
        &self,
        epoch: u64,
        socket: &UdpSocket,
        packet: &[u8],
    ) -> std::io::Result<()> {
        let Some(audio) = &self.screen_audio else {
            return Ok(());
        };
        // Keep invalidation and the nonblocking send ordered at the UDP boundary.
        let audio = audio.lock().unwrap();
        if audio.epoch == Some(epoch)
            && self.secure_transport().is_some()
            && self.ready_to_publish()
        {
            socket.send(packet)?;
        }
        Ok(())
    }

    fn invalidate_screen_audio(&self) {
        if let Some(audio) = &self.screen_audio {
            let mut audio = audio.lock().unwrap();
            audio.invalidate();
            self.published.store(false, Ordering::Release);
        }
    }

    pub(crate) fn sends_video(&self) -> bool {
        self.screen != Some(false)
    }

    pub(crate) fn receives_video(&self) -> bool {
        self.screen != Some(true)
    }

    pub(crate) fn supported_session(&self) -> bool {
        let state = self.signal.lock().unwrap();
        self.session_supported(&state)
    }

    /// Whether the session's outgoing `video_codec` selection is one this leg
    /// can run. Only a publisher depends on it, and can only send H.264. Calls
    /// and Go Live viewers stay connected whatever the sender uses: received
    /// packets are routed by payload type, and one in a codec this client
    /// cannot show is dropped while audio carries on.
    fn session_supported(&self, state: &Signal) -> bool {
        self.screen != Some(true) || state.h264
    }

    pub(crate) fn install(&self, transport: CameraTransport) {
        if self.transport.set(transport).is_ok() {
            self.active.store(true, Ordering::Release);
        }
    }

    pub(crate) fn close(&self) {
        self.active.store(false, Ordering::Release);
        self.invalidate_screen_audio();
        self.signal.lock().unwrap().invalidate_receive();
    }

    pub(crate) fn pause(&self, paused: bool) {
        self.paused.store(paused, Ordering::Release);
        if paused {
            self.invalidate_screen_audio();
            self.signal.lock().unwrap().invalidate_receive();
        }
    }

    pub(crate) fn transition(&self, pending: bool) {
        self.transitioning.store(pending, Ordering::Release);
        if pending {
            self.invalidate_screen_audio();
            self.signal.lock().unwrap().invalidate_receive();
        }
    }

    pub(crate) fn announcing(&self) -> bool {
        self.announcing.load(Ordering::Acquire)
    }

    pub(crate) fn observe(&self, op: u64, data: &Value) {
        let mut state = self.signal.lock().unwrap();
        match op {
            2 if self.transport.get().is_none() => {
                state.audio = ssrc(&data["ssrc"]);
                if let Some(stream) = self
                    .sends_video()
                    .then(|| data["streams"].as_array())
                    .flatten()
                    .and_then(|streams| {
                        streams
                            .iter()
                            .find(|stream| {
                                stream.get("type").is_none_or(|value| value == "video")
                                    && stream["rid"] == "100"
                            })
                            .or_else(|| {
                                // Voice and Go Live can return one assignment with no type or RID.
                                let [stream] = streams.as_slice() else {
                                    return None;
                                };
                                (stream.get("type").is_none_or(|value| value == "video")
                                    && stream
                                        .get("rid")
                                        .is_none_or(|value| value == "100" || value == ""))
                                .then_some(stream)
                            })
                    })
                {
                    let video = ssrc(&stream["ssrc"]);
                    let rtx = ssrc(&stream["rtx_ssrc"]);
                    if video != 0 && video != state.audio && rtx != video && rtx != state.audio {
                        state.video = video;
                        state.rtx = rtx;
                    }
                }
            },
            4 if self.transport.get().is_none() => {
                state.h264 = self.allows_h264(data);
                state.h265 = is_h265(data);
            },
            14 if data.get("video_codec").is_some() => {
                let h264 = self.allows_h264(data);
                let h265 = is_h265(data);
                if (state.h264 != h264 || state.h265 != h265) && self.announcing() {
                    if let Some(ws) = self
                        .transport
                        .get()
                        .and_then(|transport| transport.ws.upgrade())
                    {
                        let _ = ws.send(WsMessage::Camera);
                    }
                }
                state.h264 = h264;
                state.h265 = h265;
                if !self.session_supported(&state) && self.screen.is_some() {
                    self.invalidate_screen_audio();
                    state.invalidate_receive();
                }
            },
            12 | 13 => {
                let Some(user) = data["user_id"]
                    .as_str()
                    .and_then(|id| id.parse::<u64>().ok())
                    .filter(|&id| id != 0)
                else {
                    return;
                };
                if op == 13 || data.get("streams").is_some() || data.get("video_ssrc").is_some() {
                    state.sources.retain(|_, (owner, _)| *owner != user);
                    let repairs: HashMap<_, _> = state
                        .sources
                        .iter()
                        .filter_map(|(&id, &(_, rtx))| (rtx != 0).then_some((rtx, id)))
                        .collect();
                    state.repairs = repairs;
                    state.packets.retain(|packet| packet.user != user);
                }
                if op == 12 {
                    let primary = ssrc(&data["video_ssrc"]);
                    let mut primary_active = None;
                    if let Some(streams) = data["streams"].as_array() {
                        for stream in streams.iter().take(4) {
                            if stream.get("type").is_none_or(|value| value == "video") {
                                let id = ssrc(&stream["ssrc"]);
                                let active = stream["active"] != false;
                                if id == primary {
                                    primary_active = Some(active);
                                }
                                if active {
                                    state.bind(user, id, ssrc(&stream["rtx_ssrc"]));
                                }
                            }
                        }
                    }
                    if primary_active != Some(false) {
                        state.bind(user, primary, ssrc(&data["rtx_ssrc"]));
                    }
                }
            },
            _ => {},
        }
    }

    fn secure_transport(&self) -> Option<&CameraTransport> {
        let transport = self.transport.get()?;
        (self.active.load(Ordering::Acquire)
            && !self.paused.load(Ordering::Acquire)
            && !self.transitioning.load(Ordering::Acquire)
            && super::dave_version_supported(transport.version.load(Ordering::Acquire)))
        .then_some(transport)
    }

    /// The video SSRC and readiness. Ready requires H.264 and an established MLS group.
    pub fn status(&self) -> (Option<u32>, bool) {
        let state = self.signal.lock().unwrap();
        let ssrc = (state.video != 0).then_some(state.video);
        (ssrc, self.send_ready(&state) && self.ready_to_publish())
    }

    pub(crate) fn can_announce(&self) -> bool {
        self.send_ready(&self.signal.lock().unwrap())
    }

    fn ready_to_publish(&self) -> bool {
        self.screen != Some(true) || (self.announcing() && self.published.load(Ordering::Acquire))
    }

    pub(crate) fn record_announcement(&self, published: bool) {
        if let Some(audio) = &self.screen_audio {
            let state = self.signal.lock().unwrap();
            let mut audio = audio.lock().unwrap();
            let published = published && self.announcing() && self.send_ready(&state);
            if published {
                audio.enable();
            } else {
                audio.invalidate();
            }
            self.published.store(published, Ordering::Release);
        } else {
            self.published.store(published, Ordering::Release);
        }
    }

    fn allows_h264(&self, data: &Value) -> bool {
        if is_h264(data) {
            return true;
        }
        // Regular voice calls can receive `"video_codec": "unknown"` or no codec
        // in OP 4 until a client announces video via OP 12. Since we only offered
        // H.264 in SelectProtocol, allow sending unless the server explicitly picks
        // an incompatible codec (e.g. VP8/AV1).
        self.screen.is_none()
            && match data.get("video_codec") {
                None | Some(Value::Null) => true,
                Some(Value::String(codec)) => {
                    codec.is_empty() || codec.eq_ignore_ascii_case("unknown")
                },
                Some(_) => false,
            }
    }

    fn send_ready(&self, state: &Signal) -> bool {
        self.sends_video()
            && state.video != 0
            && state.h264
            && self.secure_transport().is_some_and(|transport| {
                transport
                    .dave
                    .read()
                    .unwrap()
                    .as_ref()
                    .is_some_and(davey::DaveSession::is_ready)
            })
    }

    /// Encrypt one Annex-B access unit, then packetize and send it on the voice socket.
    /// The packetizer returns RTP with no header extensions and no transport trailer.
    pub fn send(
        &self,
        frame: &[u8],
        packetize: impl FnOnce(u32, &[u8]) -> Option<Vec<Vec<u8>>>,
    ) -> std::io::Result<u32> {
        let state = self.signal.lock().unwrap();
        let Some(transport) = self.secure_transport() else {
            return Ok(0);
        };
        if !self.sends_video() || !state.h264 || state.video == 0 || !self.ready_to_publish() {
            return Ok(0);
        }
        let encrypted = {
            let mut session = transport.dave.write().unwrap();
            let Some(dave) = session.as_mut().filter(|session| session.is_ready()) else {
                return Ok(0);
            };
            dave.encrypt(davey::MediaType::VIDEO, davey::Codec::H264, frame)
                .map_err(std::io::Error::other)?
                .into_owned()
        };
        if !encrypted.ends_with(&[0xfa, 0xfa]) {
            return Err(std::io::Error::other(
                "DAVE returned an unauthenticated camera frame",
            ));
        }
        let Some(packets) = packetize(state.video, &encrypted) else {
            return Ok(0);
        };
        let mut sent = 0;
        for mut bytes in packets {
            if self.secure_transport().is_none() {
                return Ok(0);
            }
            if !(13..=1212).contains(&bytes.len())
                || bytes[0] != 0x80
                || bytes[1] & 0x7f != H264_PAYLOAD_TYPE
            {
                return Err(std::io::Error::other("Invalid camera RTP packet"));
            }
            let payload_size = bytes.len() - 12;
            bytes.resize(
                bytes.len() + transport.cipher.mode().payload_suffix_len(),
                0,
            );
            let mut rtp = MutableRtpPacket::new(&mut bytes)
                .ok_or_else(|| std::io::Error::other("Missing camera RTP header"))?;
            let payload_size = transport
                .nonce
                .lock()
                .unwrap()
                .write_packet_nonce(&mut rtp, payload_size);
            transport
                .cipher
                .encrypt_pkt_in_place(&mut rtp, payload_size)
                .map_err(|_| std::io::Error::other("Camera transport encryption failed"))?;
            match transport.socket.send(&bytes) {
                Ok(n) if n == bytes.len() => sent += 1,
                Ok(_) => return Err(std::io::Error::other("Incomplete camera UDP send")),
                Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => return Ok(0),
                Err(error) => return Err(error),
            }
        }
        Ok(sent)
    }

    /// Keep an authenticated RTCP compound packet about this connection's streams.
    pub(crate) fn receive_rtcp(&self, compound: Vec<u8>) {
        let mut state = self.signal.lock().unwrap();
        if state.feedback.len() == MAX_FEEDBACK {
            state.feedback.pop_front();
        }
        state.feedback.push_back(compound);
    }

    /// The RTCP compound packets received since the last call, oldest first.
    pub fn take_feedback(&self) -> Vec<Vec<u8>> {
        self.signal.lock().unwrap().feedback.drain(..).collect()
    }

    /// This connection's video SSRC (zero until assigned) and audio SSRC.
    pub fn local_ssrcs(&self) -> (u32, u32) {
        let state = self.signal.lock().unwrap();
        (state.video, state.audio)
    }

    /// Transport-encrypt and send one RTCP compound packet, whose first eight
    /// bytes (header and sender SSRC) stay in the clear.
    pub fn send_rtcp(&self, compound: &[u8]) -> std::io::Result<()> {
        let Some(transport) = self.secure_transport() else {
            return Ok(());
        };
        if !(8..=1200).contains(&compound.len()) {
            return Err(std::io::Error::other("Invalid RTCP packet"));
        }
        let mut bytes = compound.to_vec();
        bytes.resize(
            compound.len() + transport.cipher.mode().payload_suffix_len(),
            0,
        );
        let mut rtcp = MutableReceiverReportPacket::new(&mut bytes)
            .ok_or_else(|| std::io::Error::other("Missing RTCP header"))?;
        let payload_size = transport
            .nonce
            .lock()
            .unwrap()
            .write_packet_nonce(&mut rtcp, compound.len() - 8);
        transport
            .cipher
            .encrypt_pkt_in_place(&mut rtcp, payload_size)
            .map_err(|_| std::io::Error::other("RTCP transport encryption failed"))?;
        match transport.socket.send(&bytes) {
            // A full socket buffer drops feedback; the next report repeats it.
            Err(error) if error.kind() != std::io::ErrorKind::WouldBlock => Err(error),
            _ => Ok(()),
        }
    }

    pub(crate) fn announcement(&self, enabled: bool) -> Value {
        let state = self.signal.lock().unwrap();
        let (video, rtx, streams) = if enabled && state.h264 && state.video != 0 {
            let quality = self.quality();
            (
                state.video,
                state.rtx,
                json!([{
                    "type":"video", "rid":"100", "quality":100, "active":true,
                    "ssrc":state.video, "rtx_ssrc":state.rtx,
                    "max_bitrate":quality.bitrate,
                    "max_framerate":quality.framerate,
                    "max_resolution":{"type":"fixed",
                        "width":quality.width,
                        "height":quality.height
                    }
                }]),
            )
        } else {
            (0, 0, json!([]))
        };
        json!({"op":12,"d":{"audio_ssrc":state.audio,"video_ssrc":video,"rtx_ssrc":rtx,"streams":streams}})
    }

    /// Send the camera flag over the active voice WebSocket.
    pub fn announce(&self, enabled: bool) -> bool {
        let Some(transport) = self.transport.get() else {
            return false;
        };
        let state = self.signal.lock().unwrap();
        if !self.active.load(Ordering::Acquire) || (enabled && !self.send_ready(&state)) {
            return false;
        }
        let previous = self.announcing.swap(enabled, Ordering::AcqRel);
        if previous == enabled {
            return true;
        }
        if !enabled {
            self.invalidate_screen_audio();
        }
        if transport
            .ws
            .upgrade()
            .is_some_and(|ws| ws.send(WsMessage::Camera).is_ok())
        {
            true
        } else {
            self.announcing.store(previous, Ordering::Release);
            false
        }
    }

    pub(crate) fn receive(
        &self,
        payload_type: u8,
        id: u32,
        sequence: u16,
        timestamp: u32,
        marker: bool,
        payload: &[u8],
    ) {
        let mut state = self.signal.lock().unwrap();
        if !self.receives_video()
            || self.secure_transport().is_none()
            || payload.is_empty()
            || payload.len() > 1500
        {
            return;
        }
        let Some((codec, rtx)) = CameraCodec::from_payload(payload_type) else {
            return;
        };
        if codec == CameraCodec::H265 && !self.hevc_receive {
            return;
        }
        let (id, sequence, payload) = if rtx {
            let Some(&primary) = state.repairs.get(&id) else {
                return;
            };
            let Some(original) = payload.first_chunk::<2>() else {
                return;
            };
            (primary, u16::from_be_bytes(*original), &payload[2..])
        } else {
            (id, sequence, payload)
        };
        let Some(&(user, _)) = state.sources.get(&id) else {
            return;
        };
        if state.packets.len() == MAX_PACKETS {
            state.packets.pop_front();
        }
        state.packets.push_back(CameraPacket {
            user,
            ssrc: id,
            sequence,
            timestamp,
            marker,
            codec,
            payload: payload.to_vec(),
        });
    }

    /// Drain the recent authenticated packets, discarding packets from an inactive call.
    pub fn drain(&self) -> (u64, Vec<CameraPacket>) {
        let mut state = self.signal.lock().unwrap();
        if self.secure_transport().is_none() {
            state.packets.clear();
        }
        (state.receive_generation, state.packets.drain(..).collect())
    }

    /// Decrypt a complete Annex-B access unit for a currently announced sender.
    /// `codec` is the codec the reassembled packets carried. DAVE's decryptor
    /// takes no codec: the sender's encryptor already marked each byte range
    /// encrypted or not (for H.265, non-VCL units and VCL headers stay clear),
    /// so an exactly reassembled H.265 frame decrypts through the same call.
    pub fn decrypt(
        &self,
        generation: u64,
        user: u64,
        id: u32,
        codec: CameraCodec,
        frame: &[u8],
    ) -> Option<Vec<u8>> {
        if frame.len() < 11 || !frame.ends_with(&[0xfa, 0xfa]) {
            return None;
        }
        let state = self.signal.lock().unwrap();
        let transport = self.secure_transport()?;
        if generation != state.receive_generation
            || (codec == CameraCodec::H265 && !self.hevc_receive)
            || state.sources.get(&id)?.0 != user
        {
            return None;
        }
        let mut dave = transport.dave.write().unwrap();
        let dave = dave.as_mut().filter(|session| session.is_ready())?;
        dave.decrypt(user, davey::MediaType::VIDEO, frame).ok()
    }
}

impl Signal {
    fn invalidate_receive(&mut self) {
        self.receive_generation = self.receive_generation.wrapping_add(1);
        self.packets.clear();
    }

    fn bind(&mut self, user: u64, id: u32, repair: u32) {
        if id == 0
            || id == self.audio
            || id == self.video
            || id == self.rtx
            || self.repairs.contains_key(&id)
        {
            return;
        }
        if let Some(&(owner, existing_repair)) = self.sources.get(&id) {
            if owner != user || existing_repair != 0 {
                return;
            }
        } else if self.sources.len() >= MAX_SOURCES {
            return;
        }
        let repair = if repair == id
            || repair == self.audio
            || repair == self.video
            || repair == self.rtx
            || self.sources.contains_key(&repair)
            || self.repairs.contains_key(&repair)
        {
            0
        } else {
            repair
        };
        self.sources.insert(id, (user, repair));
        if repair != 0 {
            self.repairs.insert(repair, id);
        }
    }
}

fn ssrc(value: &Value) -> u32 {
    value
        .as_u64()
        .and_then(|value| u32::try_from(value).ok())
        .unwrap_or_default()
}

fn signalled(data: &Value) -> Option<SignalledCodec> {
    SignalledCodec::from_name(data["video_codec"].as_str()?)
}

fn is_h264(data: &Value) -> bool {
    signalled(data) == Some(SignalledCodec::H264)
}

fn is_h265(data: &Value) -> bool {
    signalled(data) == Some(SignalledCodec::H265)
}

/// The `codecs` list for SelectProtocol (opcode 1). H.265 is receive-only and
/// preferred over H.264 when the client can hardware-decode HEVC; the H.264
/// entry keeps this leg's sending role. Payload assignments are ours to pick,
/// not Discord constants.
pub(crate) fn select_codecs(sends: bool, receives: bool, hevc_receive: bool) -> Value {
    let hevc = receives && SignalledCodec::H265.decodes(hevc_receive);
    let mut codecs = vec![
        json!({"name":"opus","type":"audio","priority":1000,"payload_type":OPUS_PAYLOAD_TYPE}),
    ];
    if hevc {
        codecs.push(json!({"name":"H265","type":"video","priority":1000,"payload_type":H265_PAYLOAD_TYPE,"rtx_payload_type":H265_RTX_PAYLOAD_TYPE,"encode":false,"decode":true}));
    }
    codecs.push(json!({"name":"H264","type":"video","priority":if hevc {2000} else {1000},"payload_type":H264_PAYLOAD_TYPE,"rtx_payload_type":H264_RTX_PAYLOAD_TYPE,"encode":sends,"decode":receives}));
    json!(codecs)
}

/// Whether an RTP payload type is Discord audio.
pub(crate) fn is_audio(payload_type: u8) -> bool {
    payload_type == OPUS_PAYLOAD_TYPE
}

/// Whether an RTP payload type belongs to a video stream this client offered.
/// Routing only: `CameraMedia::receive` drops H.265 when reception is off.
pub(crate) fn supports(payload_type: u8) -> bool {
    CameraCodec::from_payload(payload_type).is_some()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_known_codec_is_modelled_and_only_usable_ones_are_offered() {
        for name in ["h264", "H265", "VP8", "vp9", "AV1"] {
            assert!(SignalledCodec::from_name(name).is_some(), "{name}");
        }
        assert_eq!(SignalledCodec::from_name("theora"), None);
        for codec in [SignalledCodec::Vp8, SignalledCodec::Vp9, SignalledCodec::Av1] {
            assert!(!codec.encodes() && !codec.decodes(true));
        }
        let offered = select_codecs(true, true, true).to_string();
        assert!(!offered.contains("VP8") && !offered.contains("AV1"));
    }

    #[test]
    fn a_viewer_stays_connected_to_a_sender_in_an_unsupported_codec() {
        let viewer = CameraMedia::new(Some(false));
        viewer.observe(4, &json!({"video_codec": "AV1"}));
        assert!(viewer.supported_session());
        let publisher = CameraMedia::new(Some(true));
        publisher.observe(4, &json!({"video_codec": "AV1"}));
        assert!(!publisher.supported_session());
    }

    #[test]
    fn rtcp_feedback_is_kept_bounded_and_taken_once() {
        let media = CameraMedia::new(None);
        for index in 0..=MAX_FEEDBACK {
            media.receive_rtcp(vec![index as u8]);
        }
        let taken = media.take_feedback();
        assert_eq!((taken.len(), taken[0][0]), (MAX_FEEDBACK, 1));
        assert!(media.take_feedback().is_empty());
    }

    #[test]
    fn screen_audio_queue_keeps_complete_stereo_frames_from_current_epoch() {
        let mut audio = ScreenAudio::new();
        audio.enable();
        let epoch = audio.epoch.unwrap();
        assert!(!audio.enqueue(epoch, &[1]));
        assert!(audio.enqueue(epoch, &[1, -1]));
        assert!(audio.take_frame().is_none());
        assert!(audio.enqueue(epoch, &vec![2; MAX_SCREEN_AUDIO_SAMPLES]));
        for _ in 0..5 {
            let (queued_epoch, samples) = audio.take_frame().unwrap();
            assert_eq!(queued_epoch, epoch);
            assert_eq!(samples, [2; STEREO_FRAME_SIZE]);
        }
        assert!(audio.take_frame().is_none());
        assert!(audio.enqueue(epoch, &[3, -3]));
        audio.invalidate();
        audio.enable();
        assert!(!audio.enqueue(epoch, &[4, -4]));
        assert!(audio.samples.is_empty());
    }

    #[test]
    fn go_live_requires_h264_and_accepts_a_single_unlabelled_assignment() {
        let camera = CameraMedia::new(Some(true));
        camera.observe(2, &json!({"ssrc": 70, "streams": [{"ssrc": 71}]}));
        assert_eq!(camera.status(), (Some(71), false));
        assert!(!camera.supported_session());
        camera.observe(4, &json!({"video_codec": "H264"}));
        camera.observe(14, &json!({"audio_codec": "opus"}));
        assert!(camera.supported_session());
        assert!(!camera.status().1);
        camera.observe(14, &json!({"video_codec": "AV1"}));
        assert!(!camera.supported_session());
    }

    #[test]
    fn connection_stats_keep_the_latest_facts() {
        let camera = CameraMedia::new(None);
        assert_eq!(camera.stats(), ConnectionStats::default());
        camera.record_heartbeat_rtt(std::time::Duration::from_millis(42));
        camera.record_encryption_mode("aead_aes256_gcm_rtpsize");
        camera.record_dave(1, Some("12345 67890"));
        let stats = camera.stats();
        assert_eq!(stats.gateway_rtt_ms, Some(42));
        assert_eq!(stats.encryption_mode.as_deref(), Some("aead_aes256_gcm_rtpsize"));
        assert_eq!((stats.dave_protocol, stats.privacy_code.as_deref()), (1, Some("12345 67890")));
        assert!(stats.dave_ready);
        camera.record_dave(0, None);
        assert_eq!(camera.stats().privacy_code, None);
        assert!(!camera.stats().dave_ready);
    }

    #[test]
    fn a_group_gap_clears_the_old_privacy_code_immediately() {
        let camera = CameraMedia::new(None);
        camera.record_dave(1, Some("12345 67890"));
        assert!(camera.stats().dave_ready);
        // Negotiating the next group: a version is named, no group yet. The
        // old code is not current and must not be reported.
        camera.record_dave(1, None);
        let stats = camera.stats();
        assert!(!stats.dave_ready);
        assert_eq!(stats.privacy_code, None);
        // The explicit gap signal drops even the negotiated version.
        camera.record_dave(1, Some("99999 00000"));
        camera.clear_dave();
        let stats = camera.stats();
        assert_eq!((stats.dave_protocol, stats.dave_ready), (0, false));
        assert_eq!(stats.privacy_code, None);
    }

    #[test]
    fn go_live_announces_the_chosen_quality() {
        let quality = VideoQuality {
            width: 2560,
            height: 1440,
            framerate: 60,
            bitrate: 12_000_000,
        };
        let camera = CameraMedia::new(Some(true)).with_quality(quality);
        camera.observe(2, &json!({"ssrc": 70, "streams": [{"ssrc": 71, "rtx_ssrc": 72}]}));
        camera.observe(4, &json!({"video_codec": "H264"}));
        let stream = &camera.announcement(true)["d"]["streams"][0];
        assert_eq!(stream["max_framerate"], 60);
        assert_eq!(stream["max_bitrate"], 12_000_000);
        assert_eq!(stream["max_resolution"]["width"], 2560);
        assert_eq!(stream["max_resolution"]["height"], 1440);
        let default = CameraMedia::new(Some(true));
        default.observe(2, &json!({"ssrc": 70, "streams": [{"ssrc": 71}]}));
        default.observe(4, &json!({"video_codec": "H264"}));
        assert_eq!(default.announcement(true)["d"]["streams"][0]["max_framerate"], 15);
        assert_eq!(
            Camera::screen_with_quality(true, Some(quality)).video_quality(),
            quality
        );
        assert_eq!(Camera::screen(true).video_quality(), VideoQuality::SCREEN);
        assert_eq!(Camera::default().video_quality(), VideoQuality::CAMERA);
    }

    #[test]
    fn regular_call_accepts_unlabelled_stream_and_deferred_h264_codec() {
        let camera = CameraMedia::new(None);
        camera.observe(
            2,
            &json!({"ssrc": 70, "streams": [{"ssrc": 71, "rtx_ssrc": 72, "rid": ""}]}),
        );
        assert_eq!(camera.status().0, Some(71));
        camera.observe(4, &json!({"audio_codec": "opus", "video_codec": "unknown"}));
        assert!(camera.signal.lock().unwrap().h264);
        camera.observe(14, &json!({"video_codec": "VP8"}));
        assert!(!camera.signal.lock().unwrap().h264);
        camera.observe(14, &json!({"video_codec": "H264"}));
        assert!(camera.signal.lock().unwrap().h264);
    }

    #[test]
    fn remote_video_uses_rtx_from_either_announcement_and_removes_inactive_sources() {
        let camera = CameraMedia::new(None);
        camera.observe(
            12,
            &json!({
                "user_id": "42", "video_ssrc": 71,
                "streams": [{"ssrc": 71, "rtx_ssrc": 72}]
            }),
        );
        assert_eq!(camera.signal.lock().unwrap().repairs.get(&72), Some(&71));
        camera.observe(
            12,
            &json!({
                "user_id": "42", "video_ssrc": 71, "rtx_ssrc": 72,
                "streams": [{"ssrc": 71, "active": false}]
            }),
        );
        let state = camera.signal.lock().unwrap();
        assert!(state.sources.is_empty());
        assert!(state.repairs.is_empty());
    }

    #[test]
    fn hevc_payloads_are_routed_by_the_advertised_assignments() {
        assert_eq!(
            CameraCodec::from_payload(101),
            Some((CameraCodec::H264, false))
        );
        assert_eq!(
            CameraCodec::from_payload(102),
            Some((CameraCodec::H264, true))
        );
        assert_eq!(
            CameraCodec::from_payload(103),
            Some((CameraCodec::H265, false))
        );
        assert_eq!(
            CameraCodec::from_payload(104),
            Some((CameraCodec::H265, true))
        );
        assert_eq!(CameraCodec::from_payload(105), None);
        assert!(supports(103) && supports(104) && !supports(105) && !supports(120));
        assert_eq!(CameraCodec::H265.payload_type(), 103);
        assert_eq!(CameraCodec::H265.name(), "H265");
    }

    #[test]
    fn hevc_is_advertised_receive_only_and_preferred_when_enabled() {
        let listed = |sends: bool, receives: bool, hevc: bool| {
            select_codecs(sends, receives, hevc)
                .as_array()
                .unwrap()
                .clone()
        };
        // A receiving leg with HEVC decode: H.265 first, H.264 demoted, and
        // H.265 never claims encoding.
        let codecs = listed(true, true, true);
        assert_eq!(codecs.len(), 3);
        assert_eq!(codecs[1]["name"], "H265");
        assert_eq!(codecs[1]["priority"], 1000);
        assert_eq!(codecs[1]["payload_type"], H265_PAYLOAD_TYPE);
        assert_eq!(codecs[1]["rtx_payload_type"], H265_RTX_PAYLOAD_TYPE);
        assert_eq!(codecs[1]["encode"], false);
        assert_eq!(codecs[1]["decode"], true);
        assert_eq!(codecs[2]["name"], "H264");
        assert_eq!(codecs[2]["priority"], 2000);
        assert_eq!(codecs[2]["encode"], true);
        // Without HEVC support the offer is the H.264-only list it always was.
        let codecs = listed(true, true, false);
        assert_eq!(codecs.len(), 2);
        assert_eq!(codecs[1]["name"], "H264");
        assert_eq!(codecs[1]["priority"], 1000);
        // A publisher-only leg never offers to receive anything.
        let codecs = listed(true, false, true);
        assert_eq!(codecs.len(), 2);
        assert_eq!(codecs[1]["name"], "H264");
        assert_eq!(codecs[1]["decode"], false);
    }

    #[test]
    fn an_h265_session_codec_supports_a_viewer_but_not_a_publisher() {
        let viewer = CameraMedia::new(Some(false)).with_hevc_receive(true);
        viewer.observe(4, &json!({"video_codec": "H265"}));
        assert!(viewer.supported_session());
        let plain_viewer = CameraMedia::new(Some(false));
        plain_viewer.observe(4, &json!({"video_codec": "H265"}));
        // It stays connected for audio; the H.265 pictures are dropped.
        assert!(plain_viewer.supported_session());
        // Sending stays H.264 on every leg, HEVC reception or not.
        let publisher = CameraMedia::new(Some(true)).with_hevc_receive(true);
        publisher.observe(4, &json!({"video_codec": "H265"}));
        assert!(!publisher.supported_session());
        publisher.observe(14, &json!({"video_codec": "H264"}));
        assert!(publisher.supported_session());
    }
}
