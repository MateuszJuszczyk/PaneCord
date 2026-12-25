//! H.264 frames on the live Songbird/DAVE connection.
use crate::{
    feedback::{self, BitrateController, KeyframeRequests},
    video::{self, VideoStream},
    video_codec::VideoCodec,
    video_sps,
};
use songbird::driver::camera::{Camera, CameraCodec, CameraMedia, CameraPacket, H264_PAYLOAD_TYPE};
pub use songbird::driver::camera::{ConnectionStats, VideoQuality};
use std::{
    collections::{HashMap, VecDeque},
    sync::Arc,
    time::{Duration, Instant},
};

const MAX_SOURCES: usize = 64;
const SOURCE_TIMEOUT: Duration = Duration::from_secs(2);
const FRAME_TIMEOUT: Duration = Duration::from_millis(500);
const REORDER_WINDOW: i16 = 16;

#[derive(Debug)]
pub struct ReceivedCameraFrame {
    pub user: u64,
    pub timestamp: u32,
    /// The codec the packets of this access unit carried.
    pub codec: VideoCodec,
    pub data: Vec<u8>,
}

/// The `pc-voice` reading of the codec songbird routed a packet under.
fn packet_codec(codec: CameraCodec) -> VideoCodec {
    match codec {
        CameraCodec::H264 => VideoCodec::H264,
        CameraCodec::H265 => VideoCodec::H265,
    }
}

/// What the capture side should do to its encoder.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct VideoControl {
    /// Target bitrate in bits per second.
    pub bitrate: u32,
    /// A receiver asked for a new keyframe since the last read.
    pub keyframe: bool,
}

/// An empty receiver report followed by a picture loss indication: RTCP compounds lead with a
/// report.
fn picture_loss(sender: u32, media: u32) -> Vec<u8> {
    let mut compound = vec![0x80, 201, 0, 1];
    compound.extend_from_slice(&sender.to_be_bytes());
    compound.extend_from_slice(&feedback::pli(sender, media));
    compound
}

#[derive(Default)]
pub(crate) struct CallCamera {
    bitrate: Option<BitrateController>,
    keyframe_requests: KeyframeRequests,
    clock: Option<Instant>,
    pub handle: Arc<Camera>,
    connection: Option<Arc<CameraMedia>>,
    send: Option<VideoStream>,
    screen: bool,
    receiving: HashMap<(u64, u32), Assembly>,
    receive_generation: u64,
}

impl CallCamera {
    /// A plain voice leg. `hevc_receive` offers receive-only H.265 alongside
    /// the camera this leg sends as H.264.
    pub fn voice(hevc_receive: bool) -> Self {
        Self {
            handle: Arc::new(Camera::default().with_hevc_receive(hevc_receive)),
            ..Self::default()
        }
    }

    pub fn screen(publish: bool, quality: Option<VideoQuality>, hevc_receive: bool) -> Self {
        Self {
            handle: Arc::new(
                Camera::screen_with_quality(publish, quality).with_hevc_receive(hevc_receive),
            ),
            screen: true,
            ..Self::default()
        }
    }

    fn refresh(&mut self) -> Option<Arc<CameraMedia>> {
        let connection = self.handle.connection();
        let same = self
            .connection
            .as_ref()
            .zip(connection.as_ref())
            .is_some_and(|(previous, current)| Arc::ptr_eq(previous, current));
        if !same {
            self.send = None;
            self.receiving.clear();
            self.bitrate = None;
            self.keyframe_requests.reset();
            self.connection = connection.clone();
        }
        connection
    }

    pub fn status(&self) -> (Option<u32>, bool) {
        self.handle
            .connection()
            .map_or((None, false), |media| media.status())
    }

    pub fn announce(&self, enabled: bool) -> bool {
        self.handle
            .connection()
            .is_some_and(|media| media.announce(enabled))
    }

    /// Read the feedback the server sent about our video and say what the encoder should do.
    /// `None` without a connection that has a video source.
    pub fn video_control(&mut self) -> Option<VideoControl> {
        let media = self.refresh()?;
        let (ssrc, _) = media.local_ssrcs();
        if ssrc == 0 {
            return None;
        }
        let now = self.millis();
        let max = self.handle.video_quality().bitrate;
        let controller = self
            .bitrate
            .get_or_insert_with(|| BitrateController::new(max));
        let mut keyframe = false;
        for compound in media.take_feedback() {
            if let Some(report) = feedback::parse_feedback(&compound, ssrc) {
                controller.apply(now, &report);
                keyframe |= report.keyframe;
            }
        }
        let bitrate = controller.target();
        Some(VideoControl {
            bitrate,
            keyframe: keyframe && self.keyframe_requests.request(now),
        })
    }

    /// Ask `user` for a new keyframe, for a decoder that cannot continue. Rate-limited.
    pub fn request_keyframe(&mut self, user: u64) {
        let Some(media) = self.refresh() else {
            return;
        };
        let now = self.millis();
        for (&(_, ssrc), assembly) in self
            .receiving
            .iter_mut()
            .filter(|(source, _)| source.0 == user)
        {
            if assembly.requests.request(now) {
                send_picture_loss(&media, ssrc);
            }
        }
    }

    /// Milliseconds since this leg first asked for the time.
    fn millis(&mut self) -> u64 {
        u64::try_from(
            self.clock
                .get_or_insert_with(Instant::now)
                .elapsed()
                .as_millis(),
        )
        .unwrap_or(u64::MAX)
    }

    pub fn send(&mut self, frame: &[u8]) -> std::io::Result<u32> {
        let Some(media) = self.refresh() else {
            return Ok(0);
        };
        if frame.is_empty() || frame.len() > video::MAX_FRAME_SIZE {
            return Ok(0);
        }
        let frame = video_sps::normalize(frame).map_err(|error| {
            std::io::Error::other(format!("Invalid H.264 access unit: {error:?}"))
        })?;
        media.send(&frame, |ssrc, encrypted| {
            if self.send.is_none_or(|stream| stream.ssrc != ssrc) {
                let mut stream = VideoStream::new(ssrc, H264_PAYLOAD_TYPE);
                if self.screen {
                    stream.timestamp_step *= 2;
                }
                self.send = Some(stream);
            }
            let mut packets = Vec::new();
            self.send
                .as_mut()?
                .packetize_h264_access_unit(encrypted, &mut packets)
                .ok()?;
            Some(packets)
        })
    }

    pub fn drain(&mut self) -> Vec<ReceivedCameraFrame> {
        let Some(media) = self.refresh() else {
            return Vec::new();
        };
        let (generation, packets) = media.drain();
        if generation != self.receive_generation {
            self.receiving.clear();
            self.receive_generation = generation;
        }
        let now = Instant::now();
        self.receiving
            .retain(|_, frame| now.duration_since(frame.touched) < SOURCE_TIMEOUT);
        let mut frames = VecDeque::new();
        for packet in packets {
            let source = (packet.user, packet.ssrc);
            if self.receiving.len() == MAX_SOURCES && !self.receiving.contains_key(&source) {
                continue;
            }
            let assembly = self
                .receiving
                .entry(source)
                .or_insert_with(|| Assembly::new(now));
            let completed = assembly.push(&packet, now).map(<[u8]>::to_vec);
            if let Some(frame) = completed
                && let Some(codec) = assembly.codec()
                && let Some(data) =
                    media.decrypt(generation, packet.user, packet.ssrc, packet.codec, &frame)
                && codec.nals(&data).next().is_some()
            {
                if frames.len() == video::MAX_QUEUED_FRAMES {
                    frames.pop_front();
                }
                frames.push_back(ReceivedCameraFrame {
                    user: packet.user,
                    timestamp: packet.timestamp,
                    codec,
                    data,
                });
            }
        }
        let millis = self.millis();
        for (&(_, ssrc), assembly) in &mut self.receiving {
            if assembly.lost && assembly.requests.request(millis) {
                assembly.lost = false;
                send_picture_loss(&media, ssrc);
            }
        }
        frames.into()
    }
}

fn send_picture_loss(media: &CameraMedia, ssrc: u32) {
    let (_, audio) = media.local_ssrcs();
    // Best effort: a lost or refused request is repeated by the next damaged frame.
    let _ = media.send_rtcp(&picture_loss(audio, ssrc));
}

/// A single access unit, including its non-VCL NAL units and DAVE trailer.
/// The marker closes the access unit, while FU-A's end bit only closes a NAL.
struct Assembly {
    touched: Instant,
    started: Instant,
    /// The codec of the access unit being assembled. A forward packet in the
    /// other codec retires the buffered unit rather than mixing formats.
    codec: Option<VideoCodec>,
    timestamp: Option<u32>,
    expected: u16,
    fragmented: bool,
    closed: bool,
    packets: usize,
    bytes: Vec<u8>,
    pending: HashMap<u16, (Vec<u8>, bool)>,
    /// Sequence number of the last packet of the last complete access unit.
    last_end: Option<u16>,
    /// Part of the stream went missing since a keyframe was last requested.
    lost: bool,
    requests: KeyframeRequests,
}

impl Assembly {
    fn new(now: Instant) -> Self {
        Self {
            touched: now,
            started: now,
            codec: None,
            timestamp: None,
            expected: 0,
            fragmented: false,
            closed: false,
            packets: 0,
            bytes: Vec::new(),
            pending: HashMap::new(),
            last_end: None,
            lost: false,
            requests: KeyframeRequests::new(),
        }
    }

    fn codec(&self) -> Option<VideoCodec> {
        self.codec
    }

    fn push(&mut self, packet: &CameraPacket, now: Instant) -> Option<&[u8]> {
        if self
            .codec
            .is_some_and(|current| current != packet_codec(packet.codec))
        {
            self.reset(packet, now);
        }
        if self.timestamp != Some(packet.timestamp) {
            if self
                .timestamp
                .is_some_and(|previous| packet.timestamp.wrapping_sub(previous) as i32 <= 0)
            {
                return None;
            }
            self.reset(packet, now);
        }
        if self.closed {
            return None;
        }
        let ahead = packet.sequence.wrapping_sub(self.expected) as i16;
        if ahead < 0 {
            return None;
        }
        self.touched = now;
        if ahead > REORDER_WINDOW || now.duration_since(self.started) >= FRAME_TIMEOUT {
            self.discard();
            return None;
        }
        if ahead > 0 {
            self.pending
                .entry(packet.sequence)
                .or_insert_with(|| (packet.payload.clone(), packet.marker));
            return None;
        }

        let mut complete = self.append_next(&packet.payload, packet.marker)?;
        while !complete {
            let (payload, marker) = self.pending.remove(&self.expected)?;
            complete = self.append_next(&payload, marker)?;
        }
        self.closed = true;
        self.pending.clear();
        self.last_end = Some(self.expected.wrapping_sub(1));
        Some(&self.bytes)
    }

    fn append_next(&mut self, payload: &[u8], marker: bool) -> Option<bool> {
        self.packets += 1;
        if self.packets > video::MAX_PACKETS
            || !self.append(payload)
            || self.bytes.len() > video::MAX_FRAME_SIZE
            || (marker && self.fragmented)
        {
            self.discard();
            return None;
        }
        self.expected = self.expected.wrapping_add(1);
        Some(marker)
    }

    fn discard(&mut self) {
        self.lost = true;
        self.last_end = None;
        self.closed = true;
        self.bytes.clear();
        self.pending.clear();
    }

    fn reset(&mut self, packet: &CameraPacket, now: Instant) {
        // An unfinished unit is being abandoned, or whole units never arrived.
        self.lost |= (self.timestamp.is_some() && !self.closed)
            || self
                .last_end
                .is_some_and(|end| end.wrapping_add(1) != packet.sequence);
        self.codec = Some(packet_codec(packet.codec));
        self.timestamp = Some(packet.timestamp);
        self.expected = packet.sequence;
        self.started = now;
        self.fragmented = false;
        self.closed = false;
        self.packets = 0;
        self.bytes.clear();
        self.pending.clear();
    }

    fn append(&mut self, payload: &[u8]) -> bool {
        match self.codec.unwrap_or(VideoCodec::H264) {
            VideoCodec::H264 => self.append_h264(payload),
            VideoCodec::H265 => self.append_h265(payload),
        }
    }

    /// RFC 7798 payloads: a single NAL unit (types 0–47), an aggregation
    /// packet (48) or a fragmentation unit (49), single layer, no DONL. The
    /// reassembly is the same Annex-B access unit the sender's DAVE encryptor
    /// saw, so H.265's unencrypted ranges (whole non-VCL units, VCL headers)
    /// survive into `decrypt` untouched.
    fn append_h265(&mut self, payload: &[u8]) -> bool {
        let Some((&indicator, body)) = payload.split_first() else {
            return false;
        };
        match (indicator >> 1) & 0x3f {
            48 if !self.fragmented => {
                let Some(units) = video::aggregate(payload, 2) else {
                    return false;
                };
                self.bytes.extend_from_slice(&units);
            }
            49 => {
                let Some((&layer, &header)) = body.first().zip(body.get(1)) else {
                    return false;
                };
                let (start, end) = (header & 0x80 != 0, header & 0x40 != 0);
                let kind = header & 0x3f;
                let data = &body[2..];
                if header & 0x20 != 0
                    || data.is_empty()
                    || start == self.fragmented
                    || (start && end)
                    || kind > 47
                {
                    return false;
                }
                if start {
                    self.bytes.extend_from_slice(&[
                        0,
                        0,
                        0,
                        1,
                        (indicator & 0x81) | (kind << 1),
                        layer,
                    ]);
                }
                self.bytes.extend_from_slice(data);
                self.fragmented = !end;
            }
            0..=47 if !self.fragmented => {
                if payload.len() < 2 {
                    return false;
                }
                self.bytes.extend_from_slice(&[0, 0, 0, 1]);
                self.bytes.extend_from_slice(payload);
            }
            _ => return false,
        }
        true
    }

    fn append_h264(&mut self, payload: &[u8]) -> bool {
        let Some((&indicator, body)) = payload.split_first() else {
            return false;
        };
        let kind = indicator & 0x1f;
        match kind {
            1..=23 if !self.fragmented => {
                self.bytes.extend_from_slice(&[0, 0, 0, 1]);
                self.bytes.extend_from_slice(payload);
            }
            24 if !self.fragmented => {
                let Some(units) = video::aggregate(payload, 1) else {
                    return false;
                };
                self.bytes.extend_from_slice(&units);
            }
            28 => {
                let Some((&header, bytes)) = body.split_first() else {
                    return false;
                };
                let (start, end) = (header & 0x80 != 0, header & 0x40 != 0);
                if header & 0x20 != 0
                    || bytes.is_empty()
                    || start == self.fragmented
                    || (start && end)
                    || !(1..=23).contains(&(header & 0x1f))
                {
                    return false;
                }
                if start {
                    self.bytes.extend_from_slice(&[
                        0,
                        0,
                        0,
                        1,
                        (indicator & 0xe0) | (header & 0x1f),
                    ]);
                }
                self.bytes.extend_from_slice(bytes);
                self.fragmented = !end;
            }
            _ => return false,
        }
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::packet::parse_rtp;
    use davey::DaveSession;

    /// Two DAVE sessions in one established group: 41 sends, 42 receives.
    fn dave_pair() -> (DaveSession, DaveSession) {
        use davey::ProposalsOperationType;
        use openmls::prelude::*;
        use openmls_basic_credential::SignatureKeyPair;
        use openmls_rust_crypto::OpenMlsRustCrypto;
        use openmls_traits::OpenMlsProvider;
        use std::num::NonZeroU16;
        use tls_codec::{Serialize as _, VLBytes};

        let version = NonZeroU16::new(1).unwrap();
        let mut alice = DaveSession::new(version, 41, 12, None).unwrap();
        let mut bob = DaveSession::new(version, 42, 12, None).unwrap();
        let external = SignatureKeyPair::new(alice.ciphersuite().signature_algorithm()).unwrap();
        let external_sender = ExternalSender::new(
            external.public().into(),
            BasicCredential::new(7_u64.to_be_bytes().into()).into(),
        );
        let external_sender = external_sender.tls_serialize_detached().unwrap();
        alice.set_external_sender(&external_sender).unwrap();
        bob.set_external_sender(&external_sender).unwrap();
        let package = bob.create_key_package().unwrap();
        let package = KeyPackageIn::tls_deserialize_exact_bytes(&package)
            .unwrap()
            .validate(
                OpenMlsRustCrypto::default().crypto(),
                ProtocolVersion::Mls10,
            )
            .unwrap();
        let proposal = ExternalProposal::new_add::<OpenMlsRustCrypto>(
            package,
            GroupId::from_slice(&12_u64.to_be_bytes()),
            alice.epoch().unwrap(),
            &external,
            SenderExtensionIndex::new(0),
        )
        .unwrap()
        .tls_serialize_detached()
        .unwrap();
        let proposal = VLBytes::from(proposal).tls_serialize_detached().unwrap();
        let exchange = alice
            .process_proposals(ProposalsOperationType::APPEND, &proposal, Some(&[41, 42]))
            .unwrap()
            .unwrap();
        alice.process_commit(&exchange.commit).unwrap();
        bob.process_welcome(exchange.welcome.as_ref().unwrap())
            .unwrap();
        (alice, bob)
    }

    #[test]
    fn dave_group_change_blocks_video_and_opus_and_rejects_old_ciphertext() {
        use davey::{Codec, MediaType};

        let (mut sender, mut receiver) = dave_pair();
        let video = [0, 0, 0, 1, 0x65, 0x88, 0x84, 0x7d, 0x7d, 0x7d];
        let opus = [0xf8, 0x82, 0x41, 0x73, 0x56];
        let old_video = sender
            .encrypt(MediaType::VIDEO, Codec::H264, &video)
            .unwrap()
            .into_owned();
        let old_audio = sender.encrypt_opus(&opus).unwrap().into_owned();
        let version = sender.protocol_version();
        sender.reinit(version, 41, 12, None).unwrap();
        receiver.reinit(version, 42, 12, None).unwrap();
        assert!(!sender.is_ready());
        for _ in 0..10 {
            assert!(sender.encrypt_opus(&opus).is_err());
            assert!(
                sender
                    .encrypt(MediaType::VIDEO, Codec::H264, &video)
                    .is_err()
            );
        }
        assert!(receiver.decrypt(41, MediaType::VIDEO, &old_video).is_err());
        assert!(receiver.decrypt(41, MediaType::AUDIO, &old_audio).is_err());

        let (mut sender, mut receiver) = dave_pair();
        assert!(receiver.decrypt(41, MediaType::VIDEO, &old_video).is_err());
        assert!(receiver.decrypt(41, MediaType::AUDIO, &old_audio).is_err());
        let next = sender.encrypt_opus(&opus).unwrap();
        assert_eq!(receiver.decrypt(41, MediaType::AUDIO, &next).unwrap(), opus);
        let next = sender
            .encrypt(MediaType::VIDEO, Codec::H264, &video)
            .unwrap();
        assert_eq!(
            receiver.decrypt(41, MediaType::VIDEO, &next).unwrap(),
            video
        );
    }

    fn h264_packet(bytes: &[u8]) -> CameraPacket {
        let rtp = parse_rtp(bytes).unwrap();
        CameraPacket {
            user: 41,
            ssrc: rtp.header.ssrc,
            timestamp: rtp.header.timestamp,
            sequence: rtp.header.sequence,
            marker: bytes[1] & 0x80 != 0,
            codec: CameraCodec::H264,
            payload: rtp.payload.to_vec(),
        }
    }

    #[test]
    #[ignore = "requires synthetic VideoToolbox frames from scripts/test-video-roundtrip.sh"]
    fn videotoolbox_frames_survive_dave_and_rtp() {
        use davey::{Codec, MediaType};
        use std::{fs, io::Write, path::PathBuf};

        let dir = PathBuf::from(std::env::var_os("PANECORD_TEST_VIDEO_DIR").unwrap());
        let (mut publisher, mut viewer) = dave_pair();
        let mut stream = VideoStream::new(77, H264_PAYLOAD_TYPE);
        let mut assembly = Assembly::new(Instant::now());
        for size in ["320x240", "640x360"] {
            let frame = fs::read(dir.join(format!("sent-{size}.h264"))).unwrap();
            let normalized = video_sps::normalize(&frame).unwrap();
            let encrypted = publisher
                .encrypt(MediaType::VIDEO, Codec::H264, &normalized)
                .unwrap();
            let mut packets = Vec::new();
            stream
                .packetize_h264_access_unit(&encrypted, &mut packets)
                .unwrap();
            let mut decoded = None;
            for bytes in &packets {
                let packet = h264_packet(bytes);
                let rebuilt = assembly.push(&packet, Instant::now());
                assert_eq!(rebuilt.is_some(), packet.marker);
                if let Some(unit) = rebuilt {
                    assert!(decoded.is_none());
                    assert!(unit == encrypted.as_ref(), "RTP changed an encrypted unit");
                    decoded = Some(viewer.decrypt(41, MediaType::VIDEO, unit).unwrap());
                }
            }
            let decoded = decoded.unwrap();
            assert!(decoded == *normalized, "DAVE changed the normalized frame");
            fs::File::create_new(dir.join(format!("received-{size}.h264")))
                .unwrap()
                .write_all(&decoded)
                .unwrap();
        }
    }

    #[test]
    fn dave_authenticates_the_h264_access_unit_after_rtp_reassembly() {
        use davey::{Codec, MediaType};

        let (mut alice, mut bob) = dave_pair();

        let mut plain = vec![0, 0, 0, 1, 0x65, 0x88, 0x84];
        plain.extend([0x7d; 3500]);
        let encrypted = alice
            .encrypt(MediaType::VIDEO, Codec::H264, &plain)
            .unwrap();
        assert_ne!(&*encrypted, &plain);
        let mut stream = VideoStream::new(77, H264_PAYLOAD_TYPE);
        let mut packets = Vec::new();
        assert!(
            stream
                .packetize_h264_access_unit(&encrypted, &mut packets)
                .unwrap()
                > 2
        );
        let now = Instant::now();
        let mut reassembly = Assembly::new(now);
        // The last packet may arrive before the missing fragment or an RTX repair.
        let received: Vec<_> = packets.iter().map(|bytes| h264_packet(bytes)).collect();
        assert!(reassembly.push(&received[0], now).is_none());
        for packet in received.iter().skip(2) {
            assert!(reassembly.push(packet, now).is_none());
        }
        let rebuilt = reassembly.push(&received[1], now).unwrap().to_vec();
        assert_eq!(&*encrypted, &rebuilt);
        let mut tampered = rebuilt.clone();
        tampered[100] ^= 1;
        assert!(bob.decrypt(41, MediaType::VIDEO, &tampered).is_err());
        assert_eq!(bob.decrypt(41, MediaType::VIDEO, &rebuilt).unwrap(), plain);
    }

    #[test]
    fn reassembles_every_nal_and_waits_for_the_marker_before_authentication() {
        let mut input = vec![
            0, 0, 0, 1, 0x67, 45, 50, 0, 0, 0, 1, 0x68, 128, 30, 0, 0, 0, 1, 0x65,
        ];
        input.extend([0x7d; 3500]);
        input.extend([0xfa, 0xfa]);
        let mut stream = VideoStream::new(77, H264_PAYLOAD_TYPE);
        stream.sequence = u16::MAX - 1;
        stream.timestamp = u32::MAX;
        let mut bytes = Vec::new();
        stream
            .packetize_h264_access_unit(&input, &mut bytes)
            .unwrap();
        let packets: Vec<_> = bytes
            .iter()
            .map(|bytes| {
                let rtp = parse_rtp(bytes).unwrap();
                CameraPacket {
                    user: 42,
                    ssrc: 77,
                    timestamp: rtp.header.timestamp,
                    sequence: rtp.header.sequence,
                    marker: bytes[1] & 0x80 != 0,
                    codec: CameraCodec::H264,
                    payload: rtp.payload.to_vec(),
                }
            })
            .collect();

        let now = Instant::now();
        let mut incomplete = Assembly::new(now);
        for (index, packet) in packets.iter().enumerate() {
            if index != 1 {
                assert!(incomplete.push(packet, now).is_none());
            }
        }
        let mut complete = Assembly::new(now);
        let frames: Vec<_> = packets
            .iter()
            .filter_map(|packet| complete.push(packet, now).map(<[u8]>::to_vec))
            .collect();
        assert_eq!(frames, [input]);
        assert!(complete.push(packets.last().unwrap(), now).is_none());
    }

    /// One H.265 NAL unit: two-byte header (type, layer 0, temporal id 1) and payload.
    fn h265_nal(kind: u8, payload: &[u8]) -> Vec<u8> {
        let mut nal = vec![kind << 1, 0x01];
        nal.extend_from_slice(payload);
        nal
    }

    fn annex_b(nals: &[Vec<u8>]) -> Vec<u8> {
        let mut out = Vec::new();
        for nal in nals {
            out.extend_from_slice(&[0, 0, 0, 1]);
            out.extend_from_slice(nal);
        }
        out
    }

    fn packet(
        codec: CameraCodec,
        timestamp: u32,
        sequence: u16,
        marker: bool,
        payload: Vec<u8>,
    ) -> CameraPacket {
        CameraPacket {
            user: 42,
            ssrc: 77,
            timestamp,
            sequence,
            marker,
            codec,
            payload,
        }
    }

    #[test]
    fn h265_access_unit_reassembles_and_dave_decrypts_with_h265_ranges() {
        use davey::{Codec, MediaType};
        use songbird::driver::camera::H265_PAYLOAD_TYPE;

        let (mut alice, mut bob) = dave_pair();
        let mut idr = h265_nal(19, &[]);
        idr.extend([0x7d; 3500]);
        let plain = annex_b(&[
            h265_nal(32, &[0x0c, 0x01, 0xff, 0xff]),
            h265_nal(33, &[0x01, 0x02, 0x03, 0x04]),
            h265_nal(34, &[0x05, 0x06]),
            idr,
        ]);
        // The sender encrypts as H.265: non-VCL units and the VCL header stay
        // clear, the rest is sealed. Reassembly must restore the exact frame.
        let encrypted = alice
            .encrypt(MediaType::VIDEO, Codec::H265, &plain)
            .unwrap();
        assert_ne!(&*encrypted, &plain);
        let mut stream = VideoStream::new(77, H265_PAYLOAD_TYPE);
        let mut packets = Vec::new();
        assert!(
            stream
                .packetize_h265_access_unit(&encrypted, &mut packets)
                .unwrap()
                > 2
        );
        let received: Vec<_> = packets
            .iter()
            .map(|bytes| {
                let rtp = parse_rtp(bytes).unwrap();
                packet(
                    CameraCodec::H265,
                    rtp.header.timestamp,
                    rtp.header.sequence,
                    bytes[1] & 0x80 != 0,
                    rtp.payload.to_vec(),
                )
            })
            .collect();
        let now = Instant::now();
        let mut reassembly = Assembly::new(now);
        assert!(reassembly.push(&received[0], now).is_none());
        for packet in received.iter().skip(2) {
            assert!(reassembly.push(packet, now).is_none());
        }
        let rebuilt = reassembly.push(&received[1], now).unwrap().to_vec();
        assert_eq!(&*encrypted, &rebuilt);
        assert_eq!(reassembly.codec(), Some(VideoCodec::H265));
        let mut tampered = rebuilt.clone();
        tampered[100] ^= 1;
        assert!(bob.decrypt(41, MediaType::VIDEO, &tampered).is_err());
        let decrypted = bob.decrypt(41, MediaType::VIDEO, &rebuilt).unwrap();
        assert_eq!(decrypted, plain);
        assert!(VideoCodec::H265.has_parameter_sets(&decrypted));
        assert!(VideoCodec::H265.is_keyframe(&decrypted));
    }

    #[test]
    fn a_codec_switch_on_one_source_discards_the_old_format() {
        let now = Instant::now();
        let mut assembly = Assembly::new(now);
        let h264 = packet(CameraCodec::H264, 3_000, 0, true, vec![0x41, 0x9a, 7]);
        assert_eq!(
            assembly.push(&h264, now).unwrap(),
            [0, 0, 0, 1, 0x41, 0x9a, 7]
        );
        assert_eq!(assembly.codec(), Some(VideoCodec::H264));
        let h265 = packet(CameraCodec::H265, 6_000, 1, true, h265_nal(1, &[7]));
        assert_eq!(
            assembly.push(&h265, now).unwrap(),
            [0, 0, 0, 1, 0x02, 0x01, 7]
        );
        assert_eq!(assembly.codec(), Some(VideoCodec::H265));
        // Even at the same timestamp, the other codec starts a fresh unit.
        let back = packet(CameraCodec::H264, 6_000, 2, true, vec![0x41, 0x9a, 9]);
        assert_eq!(
            assembly.push(&back, now).unwrap(),
            [0, 0, 0, 1, 0x41, 0x9a, 9]
        );
        assert_eq!(assembly.codec(), Some(VideoCodec::H264));
    }

    #[test]
    fn missing_packets_ask_for_a_keyframe_and_a_clean_stream_does_not() {
        let now = Instant::now();
        let nal = || vec![0x41, 0x9a, 7];
        let mut assembly = Assembly::new(now);
        for index in 0..3 {
            let next = packet(
                CameraCodec::H264,
                3_000 * u32::from(index + 1),
                index,
                true,
                nal(),
            );
            assert!(assembly.push(&next, now).is_some());
        }
        assert!(!assembly.lost);
        // A whole access unit (sequence 3) never arrived.
        assembly.push(&packet(CameraCodec::H264, 12_000, 4, true, nal()), now);
        assert!(assembly.lost);
        // A unit left unfinished when the next one starts.
        let mut assembly = Assembly::new(now);
        assembly.push(&packet(CameraCodec::H264, 3_000, 0, false, nal()), now);
        assembly.push(&packet(CameraCodec::H264, 6_000, 1, true, nal()), now);
        assert!(assembly.lost);
    }

    #[test]
    fn a_picture_loss_compound_is_readable_feedback() {
        let compound = picture_loss(9, 71);
        assert!(
            crate::feedback::parse_feedback(&compound, 71)
                .unwrap()
                .keyframe
        );
    }

    #[test]
    fn malformed_h265_packets_are_refused() {
        let now = Instant::now();
        for payload in [
            vec![0x60, 0x01, 0, 9, 0x40, 0x01], // aggregation length past the end
            vec![0x62, 0x01, 0x80 | 0x20 | 19, 1, 2], // fragmentation reserved bit set
            vec![0x26],                         // one-byte unit: no room for a header
            vec![0x64, 0x01, 1, 2],             // type 50 (PACI) is not carried
        ] {
            let mut assembly = Assembly::new(now);
            let packet = packet(CameraCodec::H265, 3_000, 0, true, payload.clone());
            assert!(
                assembly.push(&packet, now).is_none(),
                "payload {payload:02x?} must not complete a frame"
            );
        }
    }
}
