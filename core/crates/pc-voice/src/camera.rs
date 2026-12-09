//! H.264 frames on the live Songbird/DAVE connection.
use crate::{
    video::{self, VideoStream},
    video_codec::VideoCodec,
    video_sps,
};
use songbird::driver::camera::{Camera, CameraMedia, CameraPacket, H264_PAYLOAD_TYPE};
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
    pub data: Vec<u8>,
}

#[derive(Default)]
pub(crate) struct CallCamera {
    pub handle: Arc<Camera>,
    connection: Option<Arc<CameraMedia>>,
    send: Option<VideoStream>,
    screen: bool,
    receiving: HashMap<(u64, u32), Assembly>,
    receive_generation: u64,
}

impl CallCamera {
    pub fn screen(publish: bool, quality: Option<VideoQuality>) -> Self {
        Self {
            handle: Arc::new(Camera::screen_with_quality(publish, quality)),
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
            if let Some(frame) = assembly.push(&packet, now)
                && let Some(data) = media.decrypt(generation, packet.user, packet.ssrc, frame)
                && VideoCodec::H264.nals(&data).next().is_some()
            {
                if frames.len() == video::MAX_QUEUED_FRAMES {
                    frames.pop_front();
                }
                frames.push_back(ReceivedCameraFrame {
                    user: packet.user,
                    timestamp: packet.timestamp,
                    data,
                });
            }
        }
        frames.into()
    }
}

/// A single access unit, including its non-VCL NAL units and DAVE trailer.
/// The marker closes the access unit, while FU-A's end bit only closes a NAL.
struct Assembly {
    touched: Instant,
    started: Instant,
    timestamp: Option<u32>,
    expected: u16,
    fragmented: bool,
    closed: bool,
    packets: usize,
    bytes: Vec<u8>,
    pending: HashMap<u16, (Vec<u8>, bool)>,
}

impl Assembly {
    fn new(now: Instant) -> Self {
        Self {
            touched: now,
            started: now,
            timestamp: None,
            expected: 0,
            fragmented: false,
            closed: false,
            packets: 0,
            bytes: Vec::new(),
            pending: HashMap::new(),
        }
    }

    fn push(&mut self, packet: &CameraPacket, now: Instant) -> Option<&[u8]> {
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
        self.closed = true;
        self.bytes.clear();
        self.pending.clear();
    }

    fn reset(&mut self, packet: &CameraPacket, now: Instant) {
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

    #[test]
    fn dave_authenticates_the_h264_access_unit_after_rtp_reassembly() {
        use davey::{Codec, DaveSession, MediaType, ProposalsOperationType};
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
        let to_packet = |bytes: &Vec<u8>| {
            let rtp = parse_rtp(bytes).unwrap();
            CameraPacket {
                user: 41,
                ssrc: 77,
                timestamp: rtp.header.timestamp,
                sequence: rtp.header.sequence,
                marker: bytes[1] & 0x80 != 0,
                payload: rtp.payload.to_vec(),
            }
        };
        // The last packet may arrive before the missing fragment or an RTX repair.
        let received: Vec<_> = packets.iter().map(to_packet).collect();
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
}
