//! Bounded H.264 RTP packetization for one encoded frame; no socket or sender.
use crate::packet;

/// Largest encoded frame accepted, in bytes.
pub const MAX_FRAME_SIZE: usize = 65_536;
/// Largest RTP payload written for one packet, in bytes.
pub const MAX_FRAGMENT_SIZE: usize = 1_200;
/// Smallest usable payload ceiling: one indicator, one fragment header, one byte.
pub const MIN_FRAGMENT_SIZE: usize = 3;
/// Largest number of packets one frame may become.
pub const MAX_PACKETS: usize = 48;
/// 90 kHz video clock at 30 frames per second.
pub const DEFAULT_TIMESTAMP_STEP: u32 = 3_000;
/// H.264 fragmentation unit payload type.
const FU_A: u8 = 28;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum VideoError {
    /// The frame exceeds `MAX_FRAME_SIZE`.
    FrameSize,
    /// The frame needs more than `MAX_PACKETS` packets.
    PacketCount,
    /// `fragment_size` is outside `MIN_FRAGMENT_SIZE..=MAX_FRAGMENT_SIZE`.
    FragmentSize,
    /// The payload type does not fit the 7-bit RTP field.
    PayloadType,
}

/// Per-stream RTP state. `sequence` and `timestamp` advance only through
/// `packetize`, which leaves both untouched when it returns an error.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct VideoStream {
    pub ssrc: u32,
    pub payload_type: u8,
    pub sequence: u16,
    pub timestamp: u32,
    /// Clock ticks added to `timestamp` after each frame.
    pub timestamp_step: u32,
    /// Payload ceiling for one packet, including any fragment header.
    pub fragment_size: usize,
}
impl VideoStream {
    pub fn new(ssrc: u32, payload_type: u8) -> Self {
        Self {
            ssrc,
            payload_type,
            sequence: 0,
            timestamp: 0,
            timestamp_step: DEFAULT_TIMESTAMP_STEP,
            fragment_size: MAX_FRAGMENT_SIZE,
        }
    }
    /// Takes the SSRC from the video signalling; ports and bitrate stay with the caller.
    pub fn from_state(state: crate::VideoState, payload_type: u8) -> Self {
        Self::new(state.ssrc, payload_type)
    }
    /// Appends the packets for one encoded frame to `out` and returns how many
    /// were written. An empty frame writes nothing. A frame that fits in
    /// `fragment_size` becomes one packet; a larger one becomes H.264 FU-A
    /// fragments. The marker bit is set on the last packet only, the sequence
    /// advances per packet and the timestamp per frame.
    pub fn packetize(&mut self, frame: &[u8], out: &mut Vec<Vec<u8>>) -> Result<usize, VideoError> {
        if self.payload_type > 0x7f {
            return Err(VideoError::PayloadType);
        }
        if !(MIN_FRAGMENT_SIZE..=MAX_FRAGMENT_SIZE).contains(&self.fragment_size) {
            return Err(VideoError::FragmentSize);
        }
        if frame.len() > MAX_FRAME_SIZE {
            return Err(VideoError::FrameSize);
        }
        if frame.is_empty() {
            return Ok(0);
        }
        let count = if frame.len() <= self.fragment_size {
            1
        } else {
            (frame.len() - 1).div_ceil(self.fragment_size - 2)
        };
        if count > MAX_PACKETS {
            return Err(VideoError::PacketCount);
        }
        let timestamp = self.timestamp;
        let mut sequence = self.sequence;
        if count == 1 {
            out.push(self.packet(sequence, timestamp, true, frame));
            sequence = sequence.wrapping_add(1);
        } else {
            let indicator = (frame[0] & 0xe0) | FU_A;
            let nal = frame[0] & 0x1f;
            for (index, data) in frame[1..].chunks(self.fragment_size - 2).enumerate() {
                let start = index == 0;
                let end = index + 1 == count;
                let mut payload = Vec::with_capacity(2 + data.len());
                payload.push(indicator);
                payload.push((u8::from(start) << 7) | (u8::from(end) << 6) | nal);
                payload.extend_from_slice(data);
                out.push(self.packet(sequence, timestamp, end, &payload));
                sequence = sequence.wrapping_add(1);
            }
        }
        self.sequence = sequence;
        self.timestamp = timestamp.wrapping_add(self.timestamp_step);
        Ok(count)
    }
    fn packet(&self, sequence: u16, timestamp: u32, marker: bool, payload: &[u8]) -> Vec<u8> {
        let mut packet = Vec::with_capacity(12 + payload.len());
        packet.extend_from_slice(&encode_video_header(
            sequence,
            timestamp,
            self.ssrc,
            self.payload_type,
            marker,
        ));
        packet.extend_from_slice(payload);
        packet
    }
}

/// Writes the fixed 12-byte RTP header for video. The audio writer
/// `packet::encode_voice_header` fixes payload type 120 and clears the marker,
/// so this reuses its version, sequence, timestamp and SSRC bytes and replaces
/// the payload-type byte. Payload types above 127 are masked; `packetize`
/// rejects them before writing.
pub fn encode_video_header(
    sequence: u16,
    timestamp: u32,
    ssrc: u32,
    payload_type: u8,
    marker: bool,
) -> [u8; 12] {
    let mut header = packet::encode_voice_header(sequence, timestamp, ssrc);
    header[1] = (u8::from(marker) << 7) | (payload_type & 0x7f);
    header
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::packet::parse_rtp;

    fn stream() -> VideoStream {
        VideoStream::new(0x0102_0304, 96)
    }
    /// One NAL unit: header byte 0x65 (NRI 3, type 5) followed by `len - 1` bytes.
    fn frame(len: usize) -> Vec<u8> {
        let mut frame = vec![0x65];
        frame.extend((1..len).map(|n| n as u8));
        frame
    }
    #[test]
    fn small_frame_becomes_one_marked_packet() {
        let mut stream = stream();
        let mut out = Vec::new();
        let frame = frame(100);
        assert_eq!(stream.packetize(&frame, &mut out), Ok(1));
        assert_eq!(out.len(), 1);
        let parsed = parse_rtp(&out[0]).unwrap();
        assert!(parsed.header.marker);
        assert_eq!(parsed.payload, &frame[..]);
        assert_eq!(parsed.header.sequence, 0);
        assert_eq!(parsed.header.timestamp, 0);
        assert_eq!(parsed.header.ssrc, 0x0102_0304);
        assert_eq!(parsed.header.payload_type, 96);
        assert_eq!(stream.sequence, 1);
        assert_eq!(stream.timestamp, DEFAULT_TIMESTAMP_STEP);
    }
    #[test]
    fn large_frame_fragments_with_start_and_end_flags() {
        let mut stream = stream();
        stream.fragment_size = 10;
        let mut out = Vec::new();
        let frame = frame(26);
        assert_eq!(stream.packetize(&frame, &mut out), Ok(4));
        assert_eq!(out.len(), 4);
        let mut rebuilt = Vec::new();
        for (index, packet) in out.iter().enumerate() {
            let parsed = parse_rtp(packet).unwrap();
            let payload = parsed.payload;
            assert_eq!(payload[0], (0x65 & 0xe0) | FU_A);
            assert_eq!(payload[1] & 0x1f, 5);
            assert_eq!(payload[1] & 0x80 != 0, index == 0);
            assert_eq!(payload[1] & 0x40 != 0, index == 3);
            assert_eq!(parsed.header.marker, index == 3);
            assert_eq!(parsed.header.sequence, index as u16);
            assert_eq!(parsed.header.timestamp, 0);
            assert!(payload.len() <= stream.fragment_size);
            rebuilt.extend_from_slice(&payload[2..]);
        }
        assert_eq!(rebuilt, frame[1..]);
        assert_eq!(stream.sequence, 4);
        assert_eq!(stream.timestamp, DEFAULT_TIMESTAMP_STEP);
    }
    #[test]
    fn fragment_boundary_splits_only_above_the_ceiling() {
        let mut stream = stream();
        stream.fragment_size = 16;
        let mut out = Vec::new();
        assert_eq!(stream.packetize(&frame(16), &mut out), Ok(1));
        assert_eq!(stream.packetize(&frame(17), &mut out), Ok(2));
        assert_eq!(out.len(), 3);
        assert!(parse_rtp(&out[0]).unwrap().header.marker);
        assert!(!parse_rtp(&out[1]).unwrap().header.marker);
        assert!(parse_rtp(&out[2]).unwrap().header.marker);
    }
    #[test]
    fn sequence_wraps_at_sixteen_bits() {
        let mut stream = stream();
        stream.sequence = u16::MAX;
        let mut out = Vec::new();
        assert_eq!(stream.packetize(&frame(4), &mut out), Ok(1));
        assert_eq!(stream.packetize(&frame(4), &mut out), Ok(1));
        assert_eq!(out.len(), 2);
        assert_eq!(parse_rtp(&out[0]).unwrap().header.sequence, u16::MAX);
        assert_eq!(parse_rtp(&out[1]).unwrap().header.sequence, 0);
        assert_eq!(stream.sequence, 1);
    }
    #[test]
    fn timestamp_advances_once_per_frame() {
        let mut stream = stream();
        stream.fragment_size = 10;
        let mut out = Vec::new();
        for _ in 0..3 {
            assert_eq!(stream.packetize(&frame(26), &mut out), Ok(4));
        }
        assert_eq!(out.len(), 12);
        for (index, packet) in out.iter().enumerate() {
            let expected = (index / 4) as u32 * DEFAULT_TIMESTAMP_STEP;
            assert_eq!(parse_rtp(packet).unwrap().header.timestamp, expected);
        }
        assert_eq!(stream.timestamp, 3 * DEFAULT_TIMESTAMP_STEP);
    }
    #[test]
    fn empty_frame_produces_no_packets() {
        let mut stream = stream();
        let mut out = Vec::new();
        assert_eq!(stream.packetize(&[], &mut out), Ok(0));
        assert!(out.is_empty());
        assert_eq!(stream.sequence, 0);
        assert_eq!(stream.timestamp, 0);
    }
    #[test]
    fn oversized_frames_are_rejected_without_advancing_state() {
        let mut stream = stream();
        let mut out = Vec::new();
        assert_eq!(
            stream.packetize(&frame(MAX_FRAME_SIZE + 1), &mut out),
            Err(VideoError::FrameSize)
        );
        assert!(out.is_empty());
        assert_eq!(stream.sequence, 0);
        assert_eq!(stream.timestamp, 0);
        let largest = MAX_PACKETS * (MAX_FRAGMENT_SIZE - 2) + 1;
        assert_eq!(stream.packetize(&frame(largest), &mut out), Ok(MAX_PACKETS));
        out.clear();
        assert_eq!(
            stream.packetize(&frame(largest + 1), &mut out),
            Err(VideoError::PacketCount)
        );
        assert!(out.is_empty());
        assert_eq!(stream.sequence, MAX_PACKETS as u16);
        assert_eq!(stream.timestamp, DEFAULT_TIMESTAMP_STEP);
    }
    #[test]
    fn header_fields_match_stream_state() {
        let mut stream = VideoStream::new(0xdead_beef, 101);
        stream.sequence = 0x1234;
        stream.timestamp = 0x5678_9abc;
        let mut out = Vec::new();
        assert_eq!(stream.packetize(&frame(3), &mut out), Ok(1));
        assert_eq!(
            &out[0][..12],
            &[
                0x80, 0xe5, 0x12, 0x34, 0x56, 0x78, 0x9a, 0xbc, 0xde, 0xad, 0xbe, 0xef
            ]
        );
    }
    #[test]
    fn invalid_stream_settings_are_rejected() {
        let mut stream = stream();
        let mut out = Vec::new();
        stream.fragment_size = MIN_FRAGMENT_SIZE - 1;
        assert_eq!(
            stream.packetize(&frame(4), &mut out),
            Err(VideoError::FragmentSize)
        );
        stream.fragment_size = MAX_FRAGMENT_SIZE + 1;
        assert_eq!(
            stream.packetize(&frame(4), &mut out),
            Err(VideoError::FragmentSize)
        );
        stream.fragment_size = MAX_FRAGMENT_SIZE;
        stream.payload_type = 0x80;
        assert_eq!(
            stream.packetize(&frame(4), &mut out),
            Err(VideoError::PayloadType)
        );
        assert!(out.is_empty());
    }
    #[test]
    fn stream_takes_the_ssrc_from_video_signalling() {
        let state = crate::VideoState {
            ssrc: 0x0a0b_0c0d,
            port: 50_000,
            rtcp_port: 50_001,
            sink_wants: Some(2_500_000),
        };
        let stream = VideoStream::from_state(state, 96);
        assert_eq!(stream.ssrc, 0x0a0b_0c0d);
        assert_eq!(stream.payload_type, 96);
        assert_eq!(stream.sequence, 0);
        assert_eq!(stream.timestamp, 0);
        assert_eq!(stream.fragment_size, MAX_FRAGMENT_SIZE);
    }
}
