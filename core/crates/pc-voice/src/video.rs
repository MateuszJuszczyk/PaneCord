//! Bounded H.264 RTP packetization, encrypted sending and receive-side
//! depacketization for one encoded frame.
use crate::{
    Mode, TransportKey, VideoState,
    aead::{self, CounterEncoding, Receiver},
    driver::Datagram,
    packet,
    video_codec::VideoCodec,
    video_sps::{self, SpsError},
};
use std::{
    collections::VecDeque,
    net::{IpAddr, SocketAddr},
    sync::Arc,
};

/// Largest encoded frame accepted, in bytes.
pub const MAX_FRAME_SIZE: usize = 256 * 1024;
/// Largest RTP payload written for one packet, in bytes.
pub const MAX_FRAGMENT_SIZE: usize = 1_200;
/// Smallest usable payload ceiling: one indicator, one fragment header, one byte.
pub const MIN_FRAGMENT_SIZE: usize = 3;
/// Largest number of packets one frame may become.
pub const MAX_PACKETS: usize = 216;
/// 90 kHz video clock at 30 frames per second.
pub const DEFAULT_TIMESTAMP_STEP: u32 = 3_000;
/// Largest number of fragments one frame may be reassembled from.
pub const MAX_REASSEMBLY_FRAGMENTS: usize = MAX_PACKETS;
/// Longest a partial frame is held, in caller-provided milliseconds.
pub const MAX_REASSEMBLY_TIME_MS: u64 = 500;
/// Largest number of completed frames held for the next drain.
pub const MAX_QUEUED_FRAMES: usize = 8;
/// H.264 fragmentation unit payload type.
const FU_A: u8 = 28;
/// H.264 single-time aggregation packet payload type.
const STAP_A: u8 = 24;
/// H.265 fragmentation unit payload type.
const H265_FU: u8 = 49;
/// H.265 aggregation packet payload type.
const H265_AP: u8 = 48;

/// How one codec lays out an RTP payload. H.264 has a one-byte NAL header and a
/// one-byte aggregation header; H.265 has a two-byte NAL header and a two-byte
/// aggregation header, so the same plan needs different overheads.
#[derive(Clone, Copy)]
struct Layout {
    /// Bytes before the first aggregated unit.
    aggregate_header: usize,
    /// Bytes of length prefix before each aggregated unit.
    aggregate_length: usize,
    /// Bytes before the fragment data: the fragmentation payload header and its
    /// own header byte.
    fragment_header: usize,
    /// Bytes of NAL header the fragmentation header replaces.
    nal_header: usize,
    aggregate_type: u8,
    fragment_type: u8,
}
const H264_LAYOUT: Layout = Layout {
    aggregate_header: 1,
    aggregate_length: 2,
    fragment_header: 2,
    nal_header: 1,
    aggregate_type: STAP_A,
    fragment_type: FU_A,
};
/// The payload layout of one codec.
fn layout(codec: VideoCodec) -> Layout {
    match codec {
        VideoCodec::H264 => H264_LAYOUT,
        VideoCodec::H265 => H265_LAYOUT,
    }
}
const H265_LAYOUT: Layout = Layout {
    aggregate_header: 2,
    aggregate_length: 2,
    fragment_header: 3,
    nal_header: 2,
    aggregate_type: H265_AP,
    fragment_type: H265_FU,
};

/// How many fragments one NAL unit needs at this payload ceiling.
fn fragment_count(nal: &[u8], fragment_size: usize, layout: Layout) -> usize {
    (nal.len() - layout.nal_header).div_ceil(fragment_size - layout.fragment_header)
}

/// How one NAL unit of an access unit is carried.
enum Plan<'a> {
    /// Several small units in one aggregation packet.
    Aggregate(Vec<&'a [u8]>),
    /// One unit that fits a packet on its own.
    Single(&'a [u8]),
    /// One unit that needs fragmentation.
    Fragment(&'a [u8]),
}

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

/// Why a frame was not sent. Each refusal has its own variant so a caller can
/// tell a missing SSRC from a zero port or a frame the packetizer rejected.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SendError {
    /// No video SSRC has been learned for this call.
    UnknownSsrc,
    /// The video RTP port is zero.
    Port,
    /// The packetizer rejected the frame; nothing was encrypted or sent.
    Packet(VideoError),
    /// The frame's sequence parameter set could not be normalized; nothing was
    /// encrypted or sent.
    Sps(SpsError),
    /// The packet is not a valid RTP packet.
    Malformed,
    /// The packet does not carry the video SSRC.
    Ssrc,
    /// No transport key is installed for this generation.
    NotReady,
    /// Transport encryption failed; nothing was sent in the clear.
    Crypto(aead::Error),
    /// The socket accepted fewer bytes than the datagram.
    Transport,
}
impl From<VideoError> for SendError {
    fn from(value: VideoError) -> Self {
        Self::Packet(value)
    }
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
    /// The codec the frames are packetized as. H.264 unless the signalling said
    /// otherwise, because the two codecs disagree about what a payload type
    /// means.
    pub codec: VideoCodec,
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
            codec: VideoCodec::H264,
        }
    }
    /// Packetize as `codec` instead of H.264.
    pub fn with_codec(mut self, codec: VideoCodec) -> Self {
        self.codec = codec;
        self
    }
    /// Takes the SSRC from the video signalling; ports and bitrate stay with the caller.
    pub fn from_state(state: VideoState, payload_type: u8) -> Self {
        Self::new(state.ssrc, payload_type)
    }
    /// Appends the packets for one encoded frame to `out` and returns how many
    /// were written. An empty frame writes nothing. A frame that fits in
    /// `fragment_size` becomes one packet; a larger one becomes H.264 FU-A
    /// fragments. The marker bit is set on the last packet only, the sequence
    /// advances per packet and the timestamp per frame.
    pub fn packetize(&mut self, frame: &[u8], out: &mut Vec<Vec<u8>>) -> Result<usize, VideoError> {
        self.packetize_with(frame, layout(self.codec), out)
    }
    /// Packetize one NAL unit with an explicit payload layout.
    fn packetize_with(
        &mut self,
        frame: &[u8],
        layout: Layout,
        out: &mut Vec<Vec<u8>>,
    ) -> Result<usize, VideoError> {
        if self.payload_type > 0x7f {
            return Err(VideoError::PayloadType);
        }
        if self.fragment_size <= layout.fragment_header || self.fragment_size > MAX_FRAGMENT_SIZE {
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
            fragment_count(frame, self.fragment_size, layout)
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
            sequence = self.fragment(sequence, timestamp, frame, count, layout, out);
        }
        self.sequence = sequence;
        self.timestamp = timestamp.wrapping_add(self.timestamp_step);
        Ok(count)
    }
    /// Write the fragments of one NAL unit and return the next sequence number.
    /// `count` is the fragment count the caller already validated. The payload
    /// header repeats the NAL header's forbidden bit and, for H.265, its layer
    /// and temporal id; the fragment header carries the start and end flags and
    /// the original unit type.
    fn fragment(
        &self,
        mut sequence: u16,
        timestamp: u32,
        nal: &[u8],
        count: usize,
        layout: Layout,
        out: &mut Vec<Vec<u8>>,
    ) -> u16 {
        let kind = if layout.nal_header == 2 {
            (nal[0] >> 1) & 0x3f
        } else {
            nal[0] & 0x1f
        };
        let data = &nal[layout.nal_header..];
        for (index, chunk) in data
            .chunks(self.fragment_size - layout.fragment_header)
            .enumerate()
        {
            let start = index == 0;
            let end = index + 1 == count;
            let mut payload = Vec::with_capacity(layout.fragment_header + chunk.len());
            if layout.nal_header == 2 {
                payload.push((nal[0] & 0x81) | (layout.fragment_type << 1));
                payload.push(nal[1]);
            } else {
                payload.push((nal[0] & 0xe0) | layout.fragment_type);
            }
            payload.push((u8::from(start) << 7) | (u8::from(end) << 6) | kind);
            payload.extend_from_slice(chunk);
            out.push(self.packet(sequence, timestamp, end, &payload));
            sequence = sequence.wrapping_add(1);
        }
        sequence
    }
    /// Packetize one H.264 access unit: an Annex-B frame that may carry several
    /// NAL units. Small units are aggregated into a STAP-A packet, a unit that
    /// does not fit is fragmented with FU-A, and a frame with no start code is
    /// treated as a single NAL unit, which is what `packetize` already does.
    pub fn packetize_h264_access_unit(
        &mut self,
        frame: &[u8],
        out: &mut Vec<Vec<u8>>,
    ) -> Result<usize, VideoError> {
        self.packetize_access_unit(frame, VideoCodec::H264, H264_LAYOUT, out)
    }
    /// Packetize one H.265 access unit. The plan is the one H.264 uses, with the
    /// two-byte NAL header and the two-byte aggregation header H.265 defines:
    /// small units go into an AP packet, a unit that does not fit is fragmented
    /// with the H.265 FU payload type.
    pub fn packetize_h265_access_unit(
        &mut self,
        frame: &[u8],
        out: &mut Vec<Vec<u8>>,
    ) -> Result<usize, VideoError> {
        self.packetize_access_unit(frame, VideoCodec::H265, H265_LAYOUT, out)
    }
    /// The shared access-unit plan. The whole plan is built before anything is
    /// written, so a frame that would exceed `MAX_PACKETS` leaves the stream
    /// untouched.
    fn packetize_access_unit(
        &mut self,
        frame: &[u8],
        codec: VideoCodec,
        layout: Layout,
        out: &mut Vec<Vec<u8>>,
    ) -> Result<usize, VideoError> {
        if self.payload_type > 0x7f {
            return Err(VideoError::PayloadType);
        }
        if self.fragment_size <= layout.fragment_header || self.fragment_size > MAX_FRAGMENT_SIZE {
            return Err(VideoError::FragmentSize);
        }
        if frame.len() > MAX_FRAME_SIZE {
            return Err(VideoError::FrameSize);
        }
        let nals: Vec<&[u8]> = codec.nals(frame).collect();
        if nals.len() <= 1 {
            return self.packetize_with(nals.first().copied().unwrap_or(frame), layout, out);
        }
        let entry = layout.aggregate_length;
        let mut plan: Vec<Plan<'_>> = Vec::new();
        let mut aggregate: Vec<&[u8]> = Vec::new();
        let mut aggregate_bytes = layout.aggregate_header;
        for nal in nals {
            if layout.aggregate_header + entry + nal.len() <= self.fragment_size {
                if aggregate_bytes + entry + nal.len() <= self.fragment_size {
                    aggregate_bytes += entry + nal.len();
                    aggregate.push(nal);
                } else {
                    if !aggregate.is_empty() {
                        plan.push(Plan::Aggregate(std::mem::take(&mut aggregate)));
                    }
                    aggregate_bytes = layout.aggregate_header + entry + nal.len();
                    aggregate.push(nal);
                }
            } else {
                if !aggregate.is_empty() {
                    plan.push(Plan::Aggregate(std::mem::take(&mut aggregate)));
                    aggregate_bytes = layout.aggregate_header;
                }
                if nal.len() <= self.fragment_size {
                    plan.push(Plan::Single(nal));
                } else {
                    plan.push(Plan::Fragment(nal));
                }
            }
        }
        if !aggregate.is_empty() {
            plan.push(Plan::Aggregate(aggregate));
        }
        let mut count = 0usize;
        for item in &plan {
            count += match item {
                Plan::Fragment(nal) => fragment_count(nal, self.fragment_size, layout),
                _ => 1,
            };
        }
        if count > MAX_PACKETS {
            return Err(VideoError::PacketCount);
        }
        let timestamp = self.timestamp;
        let mut sequence = self.sequence;
        let mut written = 0usize;
        for item in &plan {
            let packets = match item {
                Plan::Fragment(nal) => fragment_count(nal, self.fragment_size, layout),
                _ => 1,
            };
            let marker = written + packets == count;
            match item {
                Plan::Aggregate(nals) if nals.len() > 1 => {
                    let size = layout.aggregate_header
                        + nals.iter().map(|nal| entry + nal.len()).sum::<usize>();
                    let mut payload = Vec::with_capacity(size);
                    if layout.nal_header == 2 {
                        payload.push((nals[0][0] & 0x81) | (layout.aggregate_type << 1));
                        payload.push(nals[0][1]);
                    } else {
                        payload.push((nals[0][0] & 0xe0) | layout.aggregate_type);
                    }
                    for nal in nals {
                        payload.extend_from_slice(&(nal.len() as u16).to_be_bytes());
                        payload.extend_from_slice(nal);
                    }
                    out.push(self.packet(sequence, timestamp, marker, &payload));
                    sequence = sequence.wrapping_add(1);
                }
                Plan::Aggregate(nals) => {
                    out.push(self.packet(sequence, timestamp, marker, nals[0]));
                    sequence = sequence.wrapping_add(1);
                }
                Plan::Single(nal) => {
                    out.push(self.packet(sequence, timestamp, marker, nal));
                    sequence = sequence.wrapping_add(1);
                }
                Plan::Fragment(nal) => {
                    sequence = self.fragment(sequence, timestamp, nal, packets, layout, out);
                }
            }
            written += packets;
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

/// Encrypt one plaintext video packet with the transport AEAD the audio path
/// uses. The packet must carry the video SSRC, which is authenticated as part of
/// the clear header. A packet that fails to encrypt is an error and is never
/// returned in the clear.
pub fn encrypt_packet(
    sender: &mut aead::Sender,
    ssrc: u32,
    packet: &[u8],
) -> Result<Vec<u8>, SendError> {
    if ssrc == 0 {
        return Err(SendError::UnknownSsrc);
    }
    let header = packet::rtp_header(packet).map_err(|_| SendError::Malformed)?;
    if header.ssrc != ssrc {
        return Err(SendError::Ssrc);
    }
    sender.encrypt(packet).map_err(SendError::Crypto)
}

/// Packetize one encoded frame, encrypt every packet and send it to the video
/// peer. Returns how many packets went out. The frame is rejected before any
/// encryption when the packetizer refuses it, and nothing is sent when any check
/// fails. The only await is the socket send itself.
pub async fn send_frame(
    socket: &dyn Datagram,
    sender: &mut aead::Sender,
    stream: &mut VideoStream,
    peer: SocketAddr,
    frame: &[u8],
) -> Result<usize, SendError> {
    if stream.ssrc == 0 {
        return Err(SendError::UnknownSsrc);
    }
    if peer.port() == 0 {
        return Err(SendError::Port);
    }
    // An empty frame is not a NAL unit, so it is answered before normalization
    // rather than rejected by it.
    if frame.is_empty() {
        return Ok(0);
    }
    // A receive-side VUI rewrite would invalidate the tag of the frame that
    // carried the SPS, so the SPS is normalized before it is encrypted. The
    // rewrite reads H.264 NAL headers, so another codec is left alone.
    let frame = if stream.codec == VideoCodec::H264 {
        video_sps::normalize_nal(frame).map_err(SendError::Sps)?
    } else {
        std::borrow::Cow::Borrowed(frame)
    };
    let mut packets = Vec::new();
    let count = stream.packetize(&frame, &mut packets)?;
    for packet in &packets {
        let encrypted = encrypt_packet(sender, stream.ssrc, packet)?;
        let written = socket
            .send_to(&encrypted, peer)
            .await
            .map_err(|_| SendError::Transport)?;
        if written != encrypted.len() {
            return Err(SendError::Transport);
        }
    }
    Ok(count)
}

/// Sends encrypted video packets for one stream over a voice socket. It owns no
/// transport key: the caller passes the same `aead::Sender` the audio path uses,
/// so both streams advance one nonce counter instead of reusing a key.
pub struct VideoSender {
    socket: Arc<dyn Datagram>,
    stream: VideoStream,
    peer: SocketAddr,
}
impl VideoSender {
    /// Build a sender from the learned video signalling. The address is the
    /// voice server address from discovery; the port comes from `VideoState`.
    pub fn new(
        socket: Arc<dyn Datagram>,
        address: IpAddr,
        state: VideoState,
        payload_type: u8,
    ) -> Result<Self, SendError> {
        if state.ssrc == 0 {
            return Err(SendError::UnknownSsrc);
        }
        if state.port == 0 {
            return Err(SendError::Port);
        }
        Ok(Self {
            socket,
            stream: VideoStream::from_state(state, payload_type),
            peer: SocketAddr::new(address, state.port),
        })
    }
    /// Packetize as `codec` instead of H.264. The signalling names the codec, so
    /// the caller sets it before the first frame.
    pub fn with_codec(mut self, codec: VideoCodec) -> Self {
        self.stream = self.stream.with_codec(codec);
        self
    }
    pub fn stream(&self) -> &VideoStream {
        &self.stream
    }
    /// Packetize, encrypt and send one encoded frame. Returns the packet count.
    pub async fn send_frame(
        &mut self,
        sender: &mut aead::Sender,
        frame: &[u8],
    ) -> Result<usize, SendError> {
        send_frame(
            self.socket.as_ref(),
            sender,
            &mut self.stream,
            self.peer,
            frame,
        )
        .await
    }
}

/// One reassembled encoded frame. The bytes are the encoded H.264 NAL unit the
/// sender packetized; nothing here decodes them.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct VideoFrame {
    pub ssrc: u32,
    /// The RTP timestamp every packet of the frame carried.
    pub timestamp: u32,
    pub data: Vec<u8>,
}

impl VideoFrame {
    /// Whether this frame is a recovery point for `codec`. The receiver does not know
    /// which codec the call negotiated, so the caller supplies it.
    pub fn is_keyframe(&self, codec: crate::video_codec::VideoCodec) -> bool {
        codec.is_keyframe(&self.data)
    }

    /// Whether this frame carries every parameter set a decoder needs to start.
    pub fn has_parameter_sets(&self, codec: crate::video_codec::VideoCodec) -> bool {
        codec.has_parameter_sets(&self.data)
    }
}

/// Why a datagram was not accepted. A datagram that carries another SSRC is not
/// an error: it is simply not ours, and `receive` reports it as `Ok(false)`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReceiveError {
    /// No video SSRC has been learned for this call.
    UnknownSsrc,
    /// The datagram is not a valid RTP packet.
    Malformed,
    /// Transport decryption failed.
    Crypto(aead::Error),
}

/// Whether a datagram carries the video SSRC. The RTP header is clear, so this
/// reads it without decrypting. A datagram that is not valid RTP, or that
/// carries another SSRC, is not ours.
pub fn is_video(datagram: &[u8], ssrc: u32) -> bool {
    ssrc != 0 && packet::rtp_header(datagram).is_ok_and(|header| header.ssrc == ssrc)
}

/// Parse a length-prefixed aggregation payload into an Annex-B frame. `header`
/// is the aggregation payload header, which the units follow. A unit that runs
/// past the payload, a zero length or a frame over the ceiling is refused rather
/// than truncated.
pub(crate) fn aggregate(payload: &[u8], header: usize) -> Option<Vec<u8>> {
    let mut at = header;
    let mut frame = Vec::new();
    let mut units = 0usize;
    while at < payload.len() {
        let length = payload.get(at..at + 2)?;
        let size = usize::from(u16::from_be_bytes([length[0], length[1]]));
        at += 2;
        if size == 0 {
            return None;
        }
        let unit = payload.get(at..at + size)?;
        frame.extend_from_slice(&[0, 0, 0, 1]);
        frame.extend_from_slice(unit);
        if frame.len() > MAX_FRAME_SIZE {
            return None;
        }
        at += size;
        units += 1;
    }
    (units > 0).then_some(frame)
}

/// A frame being reassembled from fragmentation packets.
struct Partial {
    timestamp: u32,
    /// The sequence number the next fragment must carry.
    expected: u16,
    /// Caller-provided milliseconds when the first fragment arrived.
    started: u64,
    fragments: usize,
    data: Vec<u8>,
}

/// Decrypts and depacketizes the video stream of one remote SSRC. It owns one
/// `aead::Receiver` for that SSRC and key, a single reassembly buffer and a
/// bounded queue of completed frames. It does not decode, pace or reorder
/// beyond the reassembly bound.
pub struct VideoReceiver {
    ssrc: u32,
    receiver: Receiver,
    /// The codec the payloads are read as. H.264 unless the signalling said
    /// otherwise, because the two codecs disagree about what a payload type
    /// means.
    codec: VideoCodec,
    pending: Option<Partial>,
    last_sequence: Option<u16>,
    frames: VecDeque<VideoFrame>,
}
impl VideoReceiver {
    /// Build a receiver for one video SSRC. The key and counter convention are
    /// the ones the audio path negotiated; the video SSRC is authenticated as
    /// part of the clear header.
    pub fn new(
        ssrc: u32,
        mode: Mode,
        key: TransportKey,
        encoding: CounterEncoding,
    ) -> Result<Self, ReceiveError> {
        if ssrc == 0 {
            return Err(ReceiveError::UnknownSsrc);
        }
        Ok(Self {
            ssrc,
            receiver: Receiver::new(mode, key, encoding),
            codec: VideoCodec::H264,
            pending: None,
            last_sequence: None,
            frames: VecDeque::new(),
        })
    }
    /// Read the payloads as `codec`. The signalling names the codec, so the
    /// caller sets it before the first datagram; a receiver left alone reads
    /// H.264, which is what the packetizer writes by default.
    pub fn with_codec(mut self, codec: VideoCodec) -> Self {
        self.codec = codec;
        self
    }
    pub fn codec(&self) -> VideoCodec {
        self.codec
    }
    pub fn ssrc(&self) -> u32 {
        self.ssrc
    }
    /// Decrypt one datagram and feed it to the reassembler. Returns whether the
    /// datagram completed a frame, which is then queued for `drain`. A datagram
    /// carrying another SSRC, a duplicate, an unusable fragment and a frame that
    /// never completes all return `Ok(false)`; only a datagram that is not valid
    /// RTP or that fails authentication is an error.
    pub fn receive(&mut self, now: u64, datagram: &[u8]) -> Result<bool, ReceiveError> {
        let header = packet::rtp_header(datagram).map_err(|_| ReceiveError::Malformed)?;
        if header.ssrc != self.ssrc {
            return Ok(false);
        }
        let plain = match self.receiver.decrypt(datagram) {
            Ok(plain) => plain,
            // A retransmission of a packet already accepted is ignored.
            Err(aead::Error::Replay) => return Ok(false),
            Err(error) => return Err(ReceiveError::Crypto(error)),
        };
        let parsed = packet::parse_rtp(&plain).map_err(|_| ReceiveError::Malformed)?;
        Ok(self.depacketize(
            now,
            parsed.header.sequence,
            parsed.header.timestamp,
            parsed.payload,
        ))
    }
    /// Take every frame completed since the last call. The queue is bounded, so
    /// a caller that stops draining loses the oldest frames instead of growing.
    pub fn drain(&mut self) -> Vec<VideoFrame> {
        self.frames.drain(..).collect()
    }
    /// Drop a partial frame held longer than the time bound.
    fn expire(&mut self, now: u64) {
        if self
            .pending
            .as_ref()
            .is_some_and(|pending| now.saturating_sub(pending.started) >= MAX_REASSEMBLY_TIME_MS)
        {
            self.pending = None;
        }
    }
    /// Reassemble one payload. Returns whether it completed a frame. An
    /// aggregation packet carries several units and completes a frame on its
    /// own; a fragmentation packet is buffered until its end flag; anything else
    /// is a single unit packet that carries the whole frame.
    fn depacketize(&mut self, now: u64, sequence: u16, timestamp: u32, payload: &[u8]) -> bool {
        self.expire(now);
        if self.last_sequence == Some(sequence) {
            return false;
        }
        self.last_sequence = Some(sequence);
        let Some(&first) = payload.first() else {
            return false;
        };
        match self.codec {
            VideoCodec::H264 if first & 0x1f == STAP_A => {
                self.pending = None;
                let Some(frame) = aggregate(payload, 1) else {
                    return false;
                };
                self.complete(timestamp, frame);
                true
            }
            VideoCodec::H265 if (first >> 1) & 0x3f == H265_AP => {
                self.pending = None;
                let Some(frame) = aggregate(payload, 2) else {
                    return false;
                };
                self.complete(timestamp, frame);
                true
            }
            VideoCodec::H264 if first & 0x1f == FU_A => {
                let Some(&header) = payload.get(1) else {
                    return false;
                };
                let start = header & 0x80 != 0;
                let end = header & 0x40 != 0;
                let data = &payload[2..];
                if !start {
                    return self.continue_fragment(sequence, timestamp, data, end);
                }
                // A new frame begins; any partial frame is abandoned.
                let mut buffer = Vec::with_capacity(1 + data.len());
                buffer.push((first & 0xe0) | (header & 0x1f));
                buffer.extend_from_slice(data);
                self.begin_fragment(now, sequence, timestamp, buffer);
                end && self.finish()
            }
            VideoCodec::H265 if (first >> 1) & 0x3f == H265_FU => {
                let (Some(&layer), Some(&header)) = (payload.get(1), payload.get(2)) else {
                    return false;
                };
                let start = header & 0x80 != 0;
                let end = header & 0x40 != 0;
                let data = &payload[3..];
                if !start {
                    return self.continue_fragment(sequence, timestamp, data, end);
                }
                let mut buffer = Vec::with_capacity(2 + data.len());
                buffer.push((first & 0x81) | ((header & 0x3f) << 1));
                buffer.push(layer);
                buffer.extend_from_slice(data);
                self.begin_fragment(now, sequence, timestamp, buffer);
                end && self.finish()
            }
            _ => {
                // A single unit packet carries the whole frame.
                self.pending = None;
                self.complete(timestamp, payload.to_vec());
                true
            }
        }
    }
    /// Start a partial frame from its first fragment.
    fn begin_fragment(&mut self, now: u64, sequence: u16, timestamp: u32, data: Vec<u8>) {
        self.pending = Some(Partial {
            timestamp,
            expected: sequence.wrapping_add(1),
            started: now,
            fragments: 1,
            data,
        });
    }
    /// Append one continuation fragment. A fragment without its start, out of
    /// order, or over a ceiling drops the frame rather than emitting a corrupt
    /// one.
    fn continue_fragment(&mut self, sequence: u16, timestamp: u32, data: &[u8], end: bool) -> bool {
        let usable = self.pending.as_ref().is_some_and(|pending| {
            pending.timestamp == timestamp
                && pending.expected == sequence
                && pending.fragments < MAX_REASSEMBLY_FRAGMENTS
                && pending.data.len().saturating_add(data.len()) <= MAX_FRAME_SIZE
        });
        if !usable {
            self.pending = None;
            return false;
        }
        let Some(pending) = self.pending.as_mut() else {
            return false;
        };
        pending.data.extend_from_slice(data);
        pending.fragments += 1;
        pending.expected = sequence.wrapping_add(1);
        end && self.finish()
    }
    /// Take the partial frame as a completed frame.
    fn finish(&mut self) -> bool {
        let Some(pending) = self.pending.take() else {
            return false;
        };
        self.complete(pending.timestamp, pending.data);
        true
    }
    /// Queue one completed frame in timestamp order, dropping the oldest when the
    /// queue is full. RTP timestamps wrap, so the comparison is the signed
    /// difference rather than the raw value. A frame whose timestamp is already
    /// queued is a duplicate and is dropped: one timestamp is one picture.
    fn complete(&mut self, timestamp: u32, data: Vec<u8>) {
        if self
            .frames
            .iter()
            .any(|queued| queued.timestamp == timestamp)
        {
            return;
        }
        if self.frames.len() == MAX_QUEUED_FRAMES {
            self.frames.pop_front();
        }
        let at = self
            .frames
            .iter()
            .position(|queued| queued.timestamp.wrapping_sub(timestamp) as i32 > 0)
            .unwrap_or(self.frames.len());
        self.frames.insert(
            at,
            VideoFrame {
                ssrc: self.ssrc,
                timestamp,
                data,
            },
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        Mode, TransportKey,
        aead::{CounterEncoding, Receiver, SenderOwner},
        packet::parse_rtp,
    };
    use pc_transport::TransportError;
    use std::sync::Mutex;

    fn stream() -> VideoStream {
        VideoStream::new(0x0102_0304, 96)
    }
    /// One NAL unit: header byte 0x65 (NRI 3, type 5) followed by `len - 1` bytes.
    fn frame(len: usize) -> Vec<u8> {
        let mut frame = vec![0x65];
        frame.extend((1..len).map(|n| n as u8));
        frame
    }
    const KEY: TransportKey = TransportKey([9; 32]);
    fn owner() -> SenderOwner {
        let mut owner = SenderOwner::new();
        owner
            .install(
                1,
                Mode::Aes256GcmRtpSize,
                KEY,
                CounterEncoding::LittleEndian,
            )
            .unwrap();
        owner
    }
    fn receiver() -> Receiver {
        Receiver::new(Mode::Aes256GcmRtpSize, KEY, CounterEncoding::LittleEndian)
    }
    fn peer() -> SocketAddr {
        "127.0.0.1:50000".parse().unwrap()
    }
    fn video_receiver() -> VideoReceiver {
        VideoReceiver::new(
            0x0102_0304,
            Mode::Aes256GcmRtpSize,
            KEY,
            CounterEncoding::LittleEndian,
        )
        .unwrap()
    }
    /// Packetize and encrypt one frame, returning the datagrams in send order.
    fn datagrams(
        sender: &mut aead::Sender,
        stream: &mut VideoStream,
        frame: &[u8],
    ) -> Vec<Vec<u8>> {
        let mut packets = Vec::new();
        stream.packetize(frame, &mut packets).unwrap();
        let mut out = Vec::with_capacity(packets.len());
        for packet in &packets {
            out.push(encrypt_packet(sender, stream.ssrc, packet).unwrap());
        }
        out
    }
    /// Records every datagram and reports a short write when `partial` is set.
    struct Fake {
        sent: Mutex<Vec<(Vec<u8>, SocketAddr)>>,
        partial: bool,
    }
    impl Fake {
        fn new(partial: bool) -> Self {
            Self {
                sent: Mutex::new(Vec::new()),
                partial,
            }
        }
        fn sent(&self) -> Vec<(Vec<u8>, SocketAddr)> {
            self.sent.lock().unwrap().clone()
        }
    }
    #[async_trait::async_trait]
    impl Datagram for Fake {
        async fn send_to(&self, data: &[u8], peer: SocketAddr) -> Result<usize, TransportError> {
            self.sent.lock().unwrap().push((data.to_vec(), peer));
            Ok(if self.partial { 1 } else { data.len() })
        }
        async fn recv_from(&self, _: &mut [u8]) -> Result<(usize, SocketAddr), TransportError> {
            std::future::pending().await
        }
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
    #[test]
    fn packet_encrypts_and_decrypts_with_the_video_ssrc() {
        let mut owner = owner();
        let sender = owner.sender(1).unwrap();
        let mut stream = stream();
        let mut out = Vec::new();
        assert_eq!(stream.packetize(&frame(100), &mut out), Ok(1));
        let encrypted = encrypt_packet(sender, stream.ssrc, &out[0]).unwrap();
        assert_ne!(encrypted, out[0]);
        assert_eq!(encrypted.len(), out[0].len() + 20);
        // The clear header, including the video SSRC, is authenticated as AAD.
        assert_eq!(&encrypted[..12], &out[0][..12]);
        assert_eq!(&encrypted[encrypted.len() - 4..], &[0, 0, 0, 0]);
        let mut receiver = receiver();
        assert_eq!(receiver.decrypt(&encrypted).unwrap(), out[0]);
        // Refusals happen before encryption and consume no nonce.
        assert_eq!(
            encrypt_packet(sender, 0xdead_beef, &out[0]),
            Err(SendError::Ssrc)
        );
        assert_eq!(
            encrypt_packet(sender, 0, &out[0]),
            Err(SendError::UnknownSsrc)
        );
        assert_eq!(
            encrypt_packet(sender, stream.ssrc, &[0; 4]),
            Err(SendError::Malformed)
        );
        let next = encrypt_packet(sender, stream.ssrc, &out[0]).unwrap();
        assert_eq!(&next[next.len() - 4..], &[1, 0, 0, 0]);
        assert_eq!(receiver.decrypt(&next).unwrap(), out[0]);
    }
    #[tokio::test]
    async fn frame_sends_the_packet_count_the_packetizer_reported() {
        let fake = Fake::new(false);
        let mut owner = owner();
        let sender = owner.sender(1).unwrap();
        let mut stream = stream();
        stream.fragment_size = 10;
        let mut probe = stream;
        let mut expected = Vec::new();
        let count = probe.packetize(&frame(26), &mut expected).unwrap();
        assert_eq!(count, 4);
        assert_eq!(
            send_frame(&fake, sender, &mut stream, peer(), &frame(26)).await,
            Ok(count)
        );
        let sent = fake.sent();
        assert_eq!(sent.len(), count);
        let mut receiver = receiver();
        for (index, (datagram, address)) in sent.iter().enumerate() {
            assert_eq!(*address, peer());
            assert_eq!(receiver.decrypt(datagram).unwrap(), expected[index]);
        }
    }
    /// A baseline SPS whose VUI asks for two reordered frames and a four-frame
    /// buffer, so the normalizer has something to rewrite.
    fn reordering_sps() -> Vec<u8> {
        let mut sps = vec![0x67];
        sps.extend_from_slice(&[
            0x42, 0x00, 0x00, 0x0f, 0xe5, 0x20, 0x0f, 0x00, 0x44, 0xd0, 0x0d, 0xa0, 0x88, 0x45,
            0x96,
        ]);
        sps
    }
    #[tokio::test]
    async fn a_sequence_parameter_set_is_normalized_before_it_is_encrypted() {
        let fake = Fake::new(false);
        let mut owner = owner();
        let sender = owner.sender(1).unwrap();
        let mut stream = stream();
        let sps = reordering_sps();
        let expected = video_sps::normalize_nal(&sps).unwrap().into_owned();
        assert_ne!(expected, sps, "the fixture must need a rewrite");
        assert_eq!(
            send_frame(&fake, sender, &mut stream, peer(), &sps).await,
            Ok(1)
        );
        let sent = fake.sent();
        assert_eq!(sent.len(), 1);
        let mut receiver = receiver();
        let plain = receiver.decrypt(&sent[0].0).unwrap();
        assert_eq!(parse_rtp(&plain).unwrap().payload, &expected[..]);
    }
    #[tokio::test]
    async fn a_frame_that_is_not_a_usable_nal_unit_is_refused_before_sending() {
        let fake = Fake::new(false);
        let mut owner = owner();
        let sender = owner.sender(1).unwrap();
        let mut stream = stream();
        assert_eq!(
            send_frame(&fake, sender, &mut stream, peer(), &[0x80, 0x00]).await,
            Err(SendError::Sps(SpsError::NalUnit))
        );
        assert!(fake.sent().is_empty());
        // The stream did not advance, so the next frame still starts at zero.
        assert_eq!(stream.sequence, 0);
        assert_eq!(stream.timestamp, 0);
    }
    #[tokio::test]
    async fn refusals_send_nothing_and_advance_nothing() {
        let fake = Fake::new(false);
        let mut owner = owner();
        let sender = owner.sender(1).unwrap();
        let mut unknown = stream();
        unknown.ssrc = 0;
        assert_eq!(
            send_frame(&fake, sender, &mut unknown, peer(), &frame(4)).await,
            Err(SendError::UnknownSsrc)
        );
        let mut stream = stream();
        assert_eq!(
            send_frame(
                &fake,
                sender,
                &mut stream,
                "127.0.0.1:0".parse().unwrap(),
                &frame(4)
            )
            .await,
            Err(SendError::Port)
        );
        assert_eq!(
            send_frame(
                &fake,
                sender,
                &mut stream,
                peer(),
                &frame(MAX_FRAME_SIZE + 1)
            )
            .await,
            Err(SendError::Packet(VideoError::FrameSize))
        );
        let largest = MAX_PACKETS * (MAX_FRAGMENT_SIZE - 2) + 1;
        assert_eq!(
            send_frame(&fake, sender, &mut stream, peer(), &frame(largest + 1)).await,
            Err(SendError::Packet(VideoError::PacketCount))
        );
        assert!(fake.sent().is_empty());
        assert_eq!(stream.sequence, 0);
        assert_eq!(stream.timestamp, 0);
    }
    #[tokio::test]
    async fn sequence_and_timestamp_advance_across_two_frames() {
        let fake = Fake::new(false);
        let mut owner = owner();
        let sender = owner.sender(1).unwrap();
        let mut stream = stream();
        stream.fragment_size = 10;
        assert_eq!(
            send_frame(&fake, sender, &mut stream, peer(), &frame(26)).await,
            Ok(4)
        );
        assert_eq!(
            send_frame(&fake, sender, &mut stream, peer(), &frame(26)).await,
            Ok(4)
        );
        let sent = fake.sent();
        assert_eq!(sent.len(), 8);
        let mut receiver = receiver();
        for (index, (datagram, _)) in sent.iter().enumerate() {
            let plain = receiver.decrypt(datagram).unwrap();
            let parsed = parse_rtp(&plain).unwrap();
            assert_eq!(parsed.header.sequence, index as u16);
            assert_eq!(
                parsed.header.timestamp,
                (index / 4) as u32 * DEFAULT_TIMESTAMP_STEP
            );
        }
        assert_eq!(stream.sequence, 8);
        assert_eq!(stream.timestamp, 2 * DEFAULT_TIMESTAMP_STEP);
    }
    #[tokio::test]
    async fn empty_frame_sends_nothing_and_reports_zero() {
        let fake = Fake::new(false);
        let mut owner = owner();
        let sender = owner.sender(1).unwrap();
        let mut stream = stream();
        assert_eq!(
            send_frame(&fake, sender, &mut stream, peer(), &[]).await,
            Ok(0)
        );
        assert!(fake.sent().is_empty());
        assert_eq!(stream.sequence, 0);
        assert_eq!(stream.timestamp, 0);
    }
    #[tokio::test]
    async fn a_short_send_is_a_transport_error() {
        let fake = Fake::new(true);
        let mut owner = owner();
        let sender = owner.sender(1).unwrap();
        let mut stream = stream();
        assert_eq!(
            send_frame(&fake, sender, &mut stream, peer(), &frame(4)).await,
            Err(SendError::Transport)
        );
        assert_eq!(fake.sent().len(), 1);
    }
    #[test]
    fn sender_refuses_unknown_ssrc_and_zero_port() {
        let socket: Arc<dyn Datagram> = Arc::new(Fake::new(false));
        let address: IpAddr = "127.0.0.1".parse().unwrap();
        let state = |ssrc, port| VideoState {
            ssrc,
            port,
            rtcp_port: 0,
            sink_wants: None,
        };
        assert_eq!(
            VideoSender::new(socket.clone(), address, state(0, 50_000), 96).err(),
            Some(SendError::UnknownSsrc)
        );
        assert_eq!(
            VideoSender::new(socket.clone(), address, state(7, 0), 96).err(),
            Some(SendError::Port)
        );
        let sender = VideoSender::new(socket, address, state(7, 50_000), 96).unwrap();
        assert_eq!(sender.stream().ssrc, 7);
        assert_eq!(sender.stream().payload_type, 96);
    }
    #[tokio::test]
    async fn sender_sends_to_the_video_port_from_state() {
        let fake = Arc::new(Fake::new(false));
        let socket: Arc<dyn Datagram> = fake.clone();
        let mut owner = owner();
        let sender = owner.sender(1).unwrap();
        let mut video = VideoSender::new(
            socket,
            "127.0.0.1".parse().unwrap(),
            VideoState {
                ssrc: 0x0102_0304,
                port: 50_000,
                rtcp_port: 50_001,
                sink_wants: Some(2_500_000),
            },
            96,
        )
        .unwrap();
        assert_eq!(video.send_frame(sender, &frame(100)).await, Ok(1));
        let sent = fake.sent();
        assert_eq!(sent.len(), 1);
        assert_eq!(sent[0].1.port(), 50_000);
        let mut receiver = receiver();
        let plain = receiver.decrypt(&sent[0].0).unwrap();
        assert_eq!(parse_rtp(&plain).unwrap().payload, &frame(100)[..]);
    }
    #[test]
    fn single_packet_frame_round_trips_through_encrypt_send_and_receive() {
        let mut owner = owner();
        let sender = owner.sender(1).unwrap();
        let mut stream = stream();
        let frame = frame(100);
        let sent = datagrams(sender, &mut stream, &frame);
        assert_eq!(sent.len(), 1);
        assert!(is_video(&sent[0], stream.ssrc));
        let mut receiver = video_receiver();
        assert!(receiver.receive(0, &sent[0]).unwrap());
        assert_eq!(
            receiver.drain(),
            vec![VideoFrame {
                ssrc: stream.ssrc,
                timestamp: 0,
                data: frame,
            }]
        );
        assert!(receiver.drain().is_empty());
    }
    #[test]
    fn completed_frames_are_queued_in_timestamp_order() {
        let mut receiver = video_receiver();
        // Three single-packet frames whose timestamps arrive out of order.
        for timestamp in [9_000u32, 3_000, 6_000] {
            receiver.complete(timestamp, vec![timestamp as u8]);
        }
        let drained: Vec<u32> = receiver.drain().iter().map(|f| f.timestamp).collect();
        assert_eq!(drained, vec![3_000, 6_000, 9_000]);
    }

    #[test]
    fn a_wrapping_timestamp_still_orders_after_the_one_before_it() {
        let mut receiver = video_receiver();
        // The clock wraps between the two frames, so a raw comparison would put
        // the later frame first.
        receiver.complete(u32::MAX - 1_000, vec![1]);
        receiver.complete(2_000, vec![2]);
        let drained: Vec<u32> = receiver.drain().iter().map(|f| f.timestamp).collect();
        assert_eq!(drained, vec![u32::MAX - 1_000, 2_000]);
    }

    #[test]
    fn a_second_frame_for_the_same_timestamp_is_dropped() {
        let mut receiver = video_receiver();
        receiver.complete(3_000, vec![1, 2, 3]);
        receiver.complete(3_000, vec![9, 9, 9]);
        let drained = receiver.drain();
        assert_eq!(drained.len(), 1);
        assert_eq!(drained[0].data, vec![1, 2, 3], "the first copy wins");
    }

    #[test]
    fn the_queue_ceiling_drops_the_earliest_frame() {
        let mut receiver = video_receiver();
        for index in 0..=MAX_QUEUED_FRAMES {
            receiver.complete(index as u32 * 3_000, vec![index as u8]);
        }
        let drained = receiver.drain();
        assert_eq!(drained.len(), MAX_QUEUED_FRAMES);
        assert_eq!(drained[0].timestamp, 3_000, "the first frame was dropped");
        assert_eq!(
            drained[MAX_QUEUED_FRAMES - 1].timestamp,
            MAX_QUEUED_FRAMES as u32 * 3_000
        );
    }

    #[test]
    fn fragmented_frame_reassembles_to_the_original_bytes() {
        let mut owner = owner();
        let sender = owner.sender(1).unwrap();
        let mut stream = stream();
        stream.fragment_size = 10;
        let frame = frame(26);
        let sent = datagrams(sender, &mut stream, &frame);
        assert_eq!(sent.len(), 4);
        let mut receiver = video_receiver();
        for (index, datagram) in sent.iter().enumerate() {
            assert_eq!(
                receiver.receive(index as u64, datagram).unwrap(),
                index == 3
            );
        }
        assert_eq!(
            receiver.drain(),
            vec![VideoFrame {
                ssrc: stream.ssrc,
                timestamp: 0,
                data: frame,
            }]
        );
    }
    #[test]
    fn out_of_order_fragment_drops_the_frame_and_emits_nothing() {
        let mut owner = owner();
        let sender = owner.sender(1).unwrap();
        let mut stream = stream();
        stream.fragment_size = 10;
        let sent = datagrams(sender, &mut stream, &frame(26));
        assert_eq!(sent.len(), 4);
        let mut receiver = video_receiver();
        for index in [0, 2, 1, 3] {
            assert!(!receiver.receive(index as u64, &sent[index]).unwrap());
        }
        assert!(receiver.drain().is_empty());
        assert!(receiver.pending.is_none());
    }
    #[test]
    fn missing_end_fragment_drops_the_frame() {
        let mut owner = owner();
        let sender = owner.sender(1).unwrap();
        let mut stream = stream();
        stream.fragment_size = 10;
        let sent = datagrams(sender, &mut stream, &frame(26));
        let mut receiver = video_receiver();
        for (index, datagram) in sent.iter().take(3).enumerate() {
            assert!(!receiver.receive(index as u64, datagram).unwrap());
        }
        assert!(receiver.pending.is_some());
        assert!(receiver.drain().is_empty());
        // The partial frame is released once the time bound passes, so the late
        // end fragment cannot complete it.
        assert!(!receiver.receive(MAX_REASSEMBLY_TIME_MS, &sent[3]).unwrap());
        assert!(receiver.pending.is_none());
        assert!(receiver.drain().is_empty());
    }
    #[test]
    fn duplicate_sequence_number_is_ignored() {
        let mut owner = owner();
        let sender = owner.sender(1).unwrap();
        let mut stream = stream();
        stream.fragment_size = 10;
        let frame = frame(26);
        let mut packets = Vec::new();
        assert_eq!(stream.packetize(&frame, &mut packets), Ok(4));
        let mut receiver = video_receiver();
        // The same datagram twice: the transport replay window rejects the repeat.
        let first = encrypt_packet(sender, stream.ssrc, &packets[0]).unwrap();
        assert!(!receiver.receive(0, &first).unwrap());
        assert!(!receiver.receive(0, &first).unwrap());
        // A re-encryption of the same sequence number is ignored by the reassembler.
        let repeat = encrypt_packet(sender, stream.ssrc, &packets[0]).unwrap();
        assert!(!receiver.receive(0, &repeat).unwrap());
        for (index, packet) in packets.iter().enumerate().skip(1) {
            let datagram = encrypt_packet(sender, stream.ssrc, packet).unwrap();
            assert_eq!(
                receiver.receive(index as u64, &datagram).unwrap(),
                index == 3
            );
        }
        assert_eq!(
            receiver.drain(),
            vec![VideoFrame {
                ssrc: stream.ssrc,
                timestamp: 0,
                data: frame,
            }]
        );
    }
    #[test]
    fn sequence_wrap_still_reassembles() {
        let mut owner = owner();
        let sender = owner.sender(1).unwrap();
        let mut stream = stream();
        stream.fragment_size = 10;
        stream.sequence = u16::MAX - 1;
        let frame = frame(26);
        let sent = datagrams(sender, &mut stream, &frame);
        assert_eq!(sent.len(), 4);
        let mut receiver = video_receiver();
        for (index, datagram) in sent.iter().enumerate() {
            assert_eq!(
                receiver.receive(index as u64, datagram).unwrap(),
                index == 3
            );
        }
        assert_eq!(
            receiver.drain(),
            vec![VideoFrame {
                ssrc: stream.ssrc,
                timestamp: 0,
                data: frame,
            }]
        );
    }
    #[test]
    fn unknown_ssrc_is_ignored_without_an_error() {
        let mut owner = owner();
        let sender = owner.sender(1).unwrap();
        let mut stream = stream();
        let sent = datagrams(sender, &mut stream, &frame(100));
        let mut foreign_stream = VideoStream::new(0xdead_beef, 96);
        let foreign = datagrams(sender, &mut foreign_stream, &frame(100));
        assert!(is_video(&foreign[0], 0xdead_beef));
        assert!(!is_video(&foreign[0], stream.ssrc));
        assert!(!is_video(&sent[0], 0xdead_beef));
        assert!(!is_video(&sent[0], 0));
        assert!(!is_video(&[], stream.ssrc));
        assert!(!is_video(&[0; 4], stream.ssrc));
        let mut receiver = video_receiver();
        assert!(!receiver.receive(0, &foreign[0]).unwrap());
        assert!(receiver.drain().is_empty());
        // A foreign datagram consumes no nonce, so the real stream still arrives.
        assert!(receiver.receive(1, &sent[0]).unwrap());
        assert_eq!(receiver.drain().len(), 1);
    }
    #[test]
    fn truncated_or_garbage_packet_does_not_panic_and_emits_nothing() {
        let mut owner = owner();
        let sender = owner.sender(1).unwrap();
        let mut stream = stream();
        let sent = datagrams(sender, &mut stream, &frame(100));
        let mut receiver = video_receiver();
        for length in 0..sent[0].len() {
            assert!(receiver.receive(0, &sent[0][..length]).is_err());
        }
        let mut garbage = sent[0].clone();
        *garbage.last_mut().unwrap() ^= 1;
        assert!(receiver.receive(0, &garbage).is_err());
        assert!(receiver.drain().is_empty());
        // A valid packet still arrives after the garbage.
        assert!(receiver.receive(1, &sent[0]).unwrap());
        assert_eq!(receiver.drain().len(), 1);
    }
    #[test]
    fn drain_returns_each_frame_once_and_empties() {
        let mut owner = owner();
        let sender = owner.sender(1).unwrap();
        let mut stream = stream();
        let mut receiver = video_receiver();
        let mut expected = Vec::new();
        for _ in 0..3 {
            let frame = frame(20);
            expected.push(VideoFrame {
                ssrc: stream.ssrc,
                timestamp: stream.timestamp,
                data: frame.clone(),
            });
            let sent = datagrams(sender, &mut stream, &frame);
            assert!(receiver.receive(0, &sent[0]).unwrap());
        }
        assert_eq!(receiver.drain(), expected);
        assert!(receiver.drain().is_empty());
        assert!(receiver.drain().is_empty());
    }
    #[test]
    fn reassembly_bounds_drop_the_frame() {
        // A fragment count above the ceiling drops the frame.
        let mut receiver = video_receiver();
        assert!(!receiver.depacketize(0, 0, 0, &[0x7c, 0x85, 1, 2]));
        for index in 1..MAX_REASSEMBLY_FRAGMENTS {
            assert!(!receiver.depacketize(0, index as u16, 0, &[0x7c, 0x05, 3]));
        }
        assert!(receiver.pending.is_some());
        assert!(!receiver.depacketize(0, MAX_REASSEMBLY_FRAGMENTS as u16, 0, &[0x7c, 0x45, 4]));
        assert!(receiver.pending.is_none());
        assert!(receiver.drain().is_empty());
        // A buffer above the frame ceiling drops the frame.
        let mut receiver = video_receiver();
        let mut start = vec![0x7c, 0x85];
        start.resize(2 + MAX_FRAME_SIZE / 2, 0);
        assert!(!receiver.depacketize(0, 0, 0, &start));
        let mut middle = vec![0x7c, 0x05];
        middle.resize(2 + MAX_FRAME_SIZE / 2, 0);
        assert!(!receiver.depacketize(0, 1, 0, &middle));
        assert!(receiver.pending.is_none());
        assert!(receiver.drain().is_empty());
    }
    #[test]
    fn receiver_refuses_an_unknown_ssrc() {
        assert_eq!(
            VideoReceiver::new(
                0,
                Mode::Aes256GcmRtpSize,
                KEY,
                CounterEncoding::LittleEndian
            )
            .err(),
            Some(ReceiveError::UnknownSsrc)
        );
        assert_eq!(video_receiver().ssrc(), 0x0102_0304);
    }
    #[test]
    fn a_reassembled_frame_reports_its_keyframe_and_parameter_sets() {
        use crate::video_codec::VideoCodec;
        let annex_b = |nals: &[&[u8]]| {
            let mut out = Vec::new();
            for nal in nals {
                out.extend_from_slice(&[0, 0, 0, 1]);
                out.extend_from_slice(nal);
            }
            out
        };
        let keyframe = VideoFrame {
            ssrc: 0x0102_0304,
            timestamp: 3_000,
            data: annex_b(&[&[0x67, 0x42], &[0x68, 0xce], &[0x65, 0x88]]),
        };
        assert!(keyframe.is_keyframe(VideoCodec::H264));
        assert!(keyframe.has_parameter_sets(VideoCodec::H264));
        // The same bytes are not an H.265 keyframe: the NAL headers mean something else.
        assert!(!keyframe.is_keyframe(VideoCodec::H265));
        let predicted = VideoFrame {
            ssrc: 0x0102_0304,
            timestamp: 6_000,
            data: annex_b(&[&[0x41, 0x9a]]),
        };
        assert!(!predicted.is_keyframe(VideoCodec::H264));
        assert!(!predicted.has_parameter_sets(VideoCodec::H264));
    }
    /// An Annex-B frame from NAL payloads, using a four-byte start code for each.
    fn annex_b(nals: &[&[u8]]) -> Vec<u8> {
        let mut out = Vec::new();
        for nal in nals {
            out.extend_from_slice(&[0, 0, 0, 1]);
            out.extend_from_slice(nal);
        }
        out
    }
    /// The RTP payload of one packet, without the 12-byte header.
    fn payload(packet: &[u8]) -> &[u8] {
        &packet[12..]
    }
    #[test]
    fn a_parameter_set_and_a_picture_share_one_stap_a_packet() {
        let sps = [0x67, 0x42, 0x00, 0x1e];
        let pps = [0x68, 0xce, 0x3c, 0x80];
        let idr = [0x65, 0x88, 0x84];
        let mut stream = stream();
        let mut out = Vec::new();
        let count = stream
            .packetize_h264_access_unit(&annex_b(&[&sps, &pps, &idr]), &mut out)
            .unwrap();
        assert_eq!(count, 1);
        assert_eq!(out.len(), 1);
        assert_eq!(
            payload(&out[0]),
            [
                0x78, // NRI 3 from the SPS, aggregation type 24
                0, 4, 0x67, 0x42, 0x00, 0x1e, //
                0, 4, 0x68, 0xce, 0x3c, 0x80, //
                0, 3, 0x65, 0x88, 0x84,
            ]
        );
        // The marker is set, because this is the only packet of the frame.
        assert_eq!(out[0][1] & 0x80, 0x80);
        assert_eq!(stream.sequence, 1);
        assert_eq!(stream.timestamp, DEFAULT_TIMESTAMP_STEP);
    }
    #[test]
    fn a_large_picture_is_fragmented_after_the_parameter_sets_are_aggregated() {
        let sps = [0x67, 0x42];
        let pps = [0x68, 0xce];
        let mut idr = vec![0x65];
        idr.extend(std::iter::repeat_n(0x88, 2_000));
        let mut stream = stream();
        let mut out = Vec::new();
        let count = stream
            .packetize_h264_access_unit(&annex_b(&[&sps, &pps, &idr]), &mut out)
            .unwrap();
        assert_eq!(count, 3);
        assert_eq!(out.len(), 3);
        // One STAP-A for the parameter sets, then two FU-A fragments.
        assert_eq!(payload(&out[0])[0] & 0x1f, STAP_A);
        assert_eq!(payload(&out[1])[0] & 0x1f, FU_A);
        assert_eq!(payload(&out[2])[0] & 0x1f, FU_A);
        // Start on the first fragment, end on the last, and the marker only on the last.
        assert_eq!(payload(&out[1])[1] & 0xc0, 0x80);
        assert_eq!(payload(&out[2])[1] & 0xc0, 0x40);
        assert_eq!(out[0][1] & 0x80, 0);
        assert_eq!(out[1][1] & 0x80, 0);
        assert_eq!(out[2][1] & 0x80, 0x80);
        assert_eq!(stream.sequence, 3);
        assert_eq!(stream.timestamp, DEFAULT_TIMESTAMP_STEP);
    }
    #[test]
    fn a_frame_without_a_start_code_falls_back_to_one_nal_unit() {
        let mut bare = stream();
        let mut out = Vec::new();
        let count = bare
            .packetize_h264_access_unit(&frame(40), &mut out)
            .unwrap();
        assert_eq!(count, 1);
        assert_eq!(payload(&out[0]), &frame(40)[..]);
        // A single Annex-B unit behaves the same way, without a STAP-A wrapper.
        let mut single = stream();
        let mut out = Vec::new();
        let count = single
            .packetize_h264_access_unit(&annex_b(&[&[0x65, 0x88]]), &mut out)
            .unwrap();
        assert_eq!(count, 1);
        assert_eq!(payload(&out[0]), &[0x65, 0x88]);
    }
    #[test]
    fn a_unit_that_fits_alone_but_not_in_an_aggregate_is_sent_on_its_own() {
        let mut stream = stream();
        stream.fragment_size = 10;
        let mut out = Vec::new();
        let count = stream
            .packetize_h264_access_unit(
                &annex_b(&[
                    &[0x67, 0x42, 0x00, 0x1e],
                    &[0x68, 0xce, 0x3c, 0x80],
                    &[0x65, 0x88],
                ]),
                &mut out,
            )
            .unwrap();
        assert_eq!(count, 3);
        assert_eq!(payload(&out[0]), &[0x67, 0x42, 0x00, 0x1e]);
        assert_eq!(payload(&out[1]), &[0x68, 0xce, 0x3c, 0x80]);
        assert_eq!(payload(&out[2]), &[0x65, 0x88]);
        assert_eq!(out[2][1] & 0x80, 0x80);
    }
    #[test]
    fn an_access_unit_that_would_exceed_the_packet_ceiling_writes_nothing() {
        let mut stream = stream();
        stream.fragment_size = MIN_FRAGMENT_SIZE;
        let mut nals: Vec<Vec<u8>> = Vec::new();
        for _ in 0..MAX_PACKETS + 1 {
            nals.push(vec![0x41, 0x9a, 0x00]);
        }
        let borrowed: Vec<&[u8]> = nals.iter().map(|nal| nal.as_slice()).collect();
        let mut out = Vec::new();
        assert_eq!(
            stream.packetize_h264_access_unit(&annex_b(&borrowed), &mut out),
            Err(VideoError::PacketCount)
        );
        assert!(out.is_empty());
        assert_eq!(stream.sequence, 0);
        assert_eq!(stream.timestamp, 0);
    }

    /// Packetize and encrypt one H.265 access unit, returning the datagrams in
    /// send order.
    fn h265_datagrams(
        sender: &mut aead::Sender,
        stream: &mut VideoStream,
        frame: &[u8],
    ) -> Vec<Vec<u8>> {
        let mut packets = Vec::new();
        stream
            .packetize_h265_access_unit(frame, &mut packets)
            .unwrap();
        let mut out = Vec::with_capacity(packets.len());
        for packet in &packets {
            out.push(encrypt_packet(sender, stream.ssrc, packet).unwrap());
        }
        out
    }
    /// An H.265 NAL header: forbidden bit clear, the type, layer 0, temporal id 1.
    fn h265_nal(kind: u8, payload: &[u8]) -> Vec<u8> {
        let mut nal = vec![kind << 1, 0x01];
        nal.extend_from_slice(payload);
        nal
    }
    #[test]
    fn h265_parameter_sets_and_a_picture_share_one_aggregation_packet() {
        let vps = h265_nal(32, &[0xaa]);
        let sps = h265_nal(33, &[0xbb]);
        let pps = h265_nal(34, &[0xcc]);
        let idr = h265_nal(19, &[0xdd]);
        let mut stream = stream().with_codec(VideoCodec::H265);
        let mut out = Vec::new();
        let count = stream
            .packetize_h265_access_unit(&annex_b(&[&vps, &sps, &pps, &idr]), &mut out)
            .unwrap();
        assert_eq!(count, 1);
        assert_eq!(
            payload(&out[0]),
            [
                0x60, 0x01, // aggregation type 48, layer 0, temporal id 1
                0, 3, 0x40, 0x01, 0xaa, //
                0, 3, 0x42, 0x01, 0xbb, //
                0, 3, 0x44, 0x01, 0xcc, //
                0, 3, 0x26, 0x01, 0xdd,
            ]
        );
        assert_eq!(out[0][1] & 0x80, 0x80);
        assert_eq!(stream.sequence, 1);
    }
    #[test]
    fn a_large_h265_picture_is_fragmented_with_the_h265_payload_type() {
        let mut idr = h265_nal(19, &[]);
        idr.extend(std::iter::repeat_n(0x88, 2_000));
        let mut stream = stream().with_codec(VideoCodec::H265);
        let mut out = Vec::new();
        let count = stream
            .packetize_h265_access_unit(&annex_b(&[&idr]), &mut out)
            .unwrap();
        assert_eq!(count, 2);
        // The payload header names type 49 and repeats the layer and temporal id.
        assert_eq!(payload(&out[0])[0], 0x62);
        assert_eq!(payload(&out[0])[1], 0x01);
        // Start on the first fragment, end on the last, and the unit type 19.
        assert_eq!(payload(&out[0])[2], 0x80 | 19);
        assert_eq!(payload(&out[1])[2], 0x40 | 19);
        assert_eq!(out[0][1] & 0x80, 0);
        assert_eq!(out[1][1] & 0x80, 0x80);
    }
    #[test]
    fn an_h265_frame_without_a_start_code_falls_back_to_one_unit() {
        let unit = h265_nal(19, &[0x88, 0x84]);
        let mut stream = stream().with_codec(VideoCodec::H265);
        let mut out = Vec::new();
        let count = stream.packetize(&unit, &mut out).unwrap();
        assert_eq!(count, 1);
        assert_eq!(payload(&out[0]), &unit[..]);
    }
    #[test]
    fn a_stap_a_packet_reassembles_into_an_annex_b_frame() {
        let mut receiver = video_receiver();
        let payload = [
            0x78, // NRI 3, aggregation type 24
            0, 4, 0x67, 0x42, 0x00, 0x1e, //
            0, 4, 0x68, 0xce, 0x3c, 0x80, //
            0, 3, 0x65, 0x88, 0x84,
        ];
        assert!(receiver.depacketize(0, 1, 3_000, &payload));
        let frames = receiver.drain();
        assert_eq!(frames.len(), 1);
        assert_eq!(
            frames[0].data,
            annex_b(&[
                &[0x67, 0x42, 0x00, 0x1e],
                &[0x68, 0xce, 0x3c, 0x80],
                &[0x65, 0x88, 0x84]
            ])
        );
        // The reassembled frame is a recovery point with its parameter sets.
        assert!(frames[0].is_keyframe(VideoCodec::H264));
        assert!(frames[0].has_parameter_sets(VideoCodec::H264));
    }
    #[test]
    fn an_h265_aggregation_packet_reassembles_into_an_annex_b_frame() {
        let mut receiver = video_receiver().with_codec(VideoCodec::H265);
        let payload = [
            0x60, 0x01, // aggregation type 48, layer 0, temporal id 1
            0, 3, 0x40, 0x01, 0xaa, //
            0, 3, 0x42, 0x01, 0xbb, //
            0, 3, 0x44, 0x01, 0xcc, //
            0, 3, 0x26, 0x01, 0xdd,
        ];
        assert!(receiver.depacketize(0, 1, 3_000, &payload));
        let frames = receiver.drain();
        assert_eq!(frames.len(), 1);
        assert_eq!(
            frames[0].data,
            annex_b(&[
                &[0x40, 0x01, 0xaa],
                &[0x42, 0x01, 0xbb],
                &[0x44, 0x01, 0xcc],
                &[0x26, 0x01, 0xdd],
            ])
        );
        assert!(frames[0].is_keyframe(VideoCodec::H265));
        assert!(frames[0].has_parameter_sets(VideoCodec::H265));
    }
    #[test]
    fn h265_fragments_reassemble_to_the_original_unit() {
        let mut owner = owner();
        let sender = owner.sender(1).unwrap();
        let mut stream = stream().with_codec(VideoCodec::H265);
        let mut idr = h265_nal(19, &[]);
        idr.extend(std::iter::repeat_n(0x88, 2_000));
        let sent = h265_datagrams(sender, &mut stream, &annex_b(&[&idr]));
        assert_eq!(sent.len(), 2);
        let mut receiver = video_receiver().with_codec(VideoCodec::H265);
        for datagram in &sent {
            receiver.receive(0, datagram).unwrap();
        }
        let frames = receiver.drain();
        assert_eq!(frames.len(), 1);
        assert_eq!(frames[0].data, idr);
        assert!(frames[0].is_keyframe(VideoCodec::H265));
    }
    #[test]
    fn an_h265_aggregation_packet_round_trips_through_the_receiver() {
        let mut owner = owner();
        let sender = owner.sender(1).unwrap();
        let mut stream = stream().with_codec(VideoCodec::H265);
        let vps = h265_nal(32, &[0xaa]);
        let sps = h265_nal(33, &[0xbb]);
        let pps = h265_nal(34, &[0xcc]);
        let idr = h265_nal(19, &[0xdd]);
        let sent = h265_datagrams(sender, &mut stream, &annex_b(&[&vps, &sps, &pps, &idr]));
        assert_eq!(sent.len(), 1);
        let mut receiver = video_receiver().with_codec(VideoCodec::H265);
        assert!(receiver.receive(0, &sent[0]).unwrap());
        let frames = receiver.drain();
        assert_eq!(frames.len(), 1);
        assert_eq!(frames[0].data, annex_b(&[&vps, &sps, &pps, &idr]));
        assert!(frames[0].has_parameter_sets(VideoCodec::H265));
    }
    #[test]
    fn a_malformed_aggregation_payload_emits_nothing() {
        let mut receiver = video_receiver();
        // A length that runs past the payload.
        assert!(!receiver.depacketize(0, 1, 3_000, &[0x78, 0, 9, 0x67]));
        // A zero length.
        assert!(!receiver.depacketize(0, 2, 3_000, &[0x78, 0, 0]));
        // A header with no units at all.
        assert!(!receiver.depacketize(0, 3, 3_000, &[0x78]));
        assert!(receiver.drain().is_empty());
    }
    #[tokio::test]
    async fn a_sender_packetizes_h265_when_told_to() {
        let fake = Arc::new(Fake::new(false));
        let socket: Arc<dyn Datagram> = fake.clone();
        let mut owner = owner();
        let sender = owner.sender(1).unwrap();
        let mut video = VideoSender::new(
            socket,
            "127.0.0.1".parse().unwrap(),
            VideoState {
                ssrc: 0x0102_0304,
                port: 50_000,
                rtcp_port: 50_001,
                sink_wants: None,
            },
            96,
        )
        .unwrap()
        .with_codec(VideoCodec::H265);
        assert_eq!(video.stream().codec, VideoCodec::H265);
        let mut idr = h265_nal(19, &[]);
        idr.extend(std::iter::repeat_n(0x88, 2_000));
        assert_eq!(video.send_frame(sender, &annex_b(&[&idr])).await, Ok(2));
        let sent = fake.sent();
        assert_eq!(sent.len(), 2);
        let mut receiver = receiver();
        let plain = receiver.decrypt(&sent[0].0).unwrap();
        // The payload header names the H.265 fragmentation type, not FU-A.
        assert_eq!(parse_rtp(&plain).unwrap().payload[0], 0x62);
    }
    #[test]
    fn a_receiver_reads_h264_unless_told_otherwise() {
        assert_eq!(video_receiver().codec(), VideoCodec::H264);
        assert_eq!(
            video_receiver().with_codec(VideoCodec::H265).codec(),
            VideoCodec::H265
        );
        // The same payload means different things, so the codec decides.
        let mut h264 = video_receiver();
        assert!(h264.depacketize(0, 1, 3_000, &[0x78, 0, 2, 0x65, 0x88]));
        assert_eq!(h264.drain().len(), 1);
        let mut h265 = video_receiver().with_codec(VideoCodec::H265);
        // 0x78 is type 60 in H.265, which is not an aggregation packet, so the
        // payload is taken as one unit rather than parsed as lengths.
        assert!(h265.depacketize(0, 1, 3_000, &[0x78, 0, 2, 0x65, 0x88]));
        assert_eq!(h265.drain()[0].data, vec![0x78, 0, 2, 0x65, 0x88]);
    }
}
