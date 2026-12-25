//! Ogg Opus encoding for Discord voice messages (RFC 7845).
//!
//! Uses the already-linked `libopus` (via `songbird::driver::opus`) to encode
//! mono 48 kHz frames into a self-contained Ogg stream suitable for upload and
//! native playback.

use songbird::driver::opus::{Application, Bitrate, Channels, Encoder};

/// Discord voice messages are encoded at 48 kHz mono (20 ms frames = 960 samples).
pub const VOICE_SAMPLE_RATE: u32 = 48_000;
/// 20 ms frame at 48 kHz.
pub const FRAME_SAMPLES: usize = 960;
/// Maximum input duration accepted by the encoder (5 minutes).
pub const MAX_VOICE_DURATION_SECS: f64 = 300.0;
/// Maximum number of waveform amplitude buckets Discord stores.
pub const MAX_WAVEFORM_BUCKETS: usize = 256;
/// Target Opus bitrate for speech (32 kbps ≈ 4 KB/s).
const VOICE_BITRATE_BPS: i32 = 32_000;
/// Maximum Opus packet size (RFC 6716 §3.2.1).
const MAX_PACKET_BYTES: usize = 1275;
/// Fixed Ogg stream serial number (deterministic for offline tests).
const OGG_SERIAL: u32 = 0x5041_4E45; // "PANE"

/// Encoded voice message payload ready for upload.
#[derive(Debug, Clone, PartialEq)]
pub struct EncodedVoiceMessage {
    pub ogg_bytes: Vec<u8>,
    pub duration_secs: f64,
    pub waveform: Vec<u8>,
}

/// Errors produced while encoding a voice message.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum VoiceMessageError {
    EmptyInput,
    InvalidSampleRate(u32),
    TooLong,
    Codec(String),
}

impl std::fmt::Display for VoiceMessageError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::EmptyInput => f.write_str("voice message has no audio samples"),
            Self::InvalidSampleRate(rate) => write!(f, "unsupported sample rate: {rate} Hz"),
            Self::TooLong => f.write_str("voice message exceeds maximum duration"),
            Self::Codec(msg) => write!(f, "opus codec error: {msg}"),
        }
    }
}

impl std::error::Error for VoiceMessageError {}

/// Resample mono `i16` PCM to 48 kHz using linear interpolation when needed.
fn resample_to_48k(samples: &[i16], sample_rate: u32) -> Vec<i16> {
    if sample_rate == VOICE_SAMPLE_RATE || samples.len() <= 1 {
        return samples.to_vec();
    }
    let ratio = f64::from(sample_rate) / f64::from(VOICE_SAMPLE_RATE);
    let out_len = ((samples.len() as f64) / ratio).round().max(1.0) as usize;
    let max_idx = samples.len() - 1;
    let mut out = Vec::with_capacity(out_len);
    for i in 0..out_len {
        let pos = i as f64 * ratio;
        let idx = (pos.floor() as usize).min(max_idx);
        let next = (idx + 1).min(max_idx);
        let frac = pos - idx as f64;
        let a = f64::from(samples[idx]);
        let b = f64::from(samples[next]);
        let val = (a + (b - a) * frac).round().clamp(-32768.0, 32767.0) as i16;
        out.push(val);
    }
    out
}

/// Compute Discord waveform samples (`0..=255`, up to 256 buckets).
/// Pure silence yields all zeros without producing NaN.
pub fn compute_waveform(samples: &[i16], bucket_count: usize) -> Vec<u8> {
    if samples.is_empty() || bucket_count == 0 {
        return Vec::new();
    }
    let buckets = bucket_count.min(MAX_WAVEFORM_BUCKETS).min(samples.len());
    let mut rms = Vec::with_capacity(buckets);
    let mut peak = 0.0_f64;
    for i in 0..buckets {
        let start = i * samples.len() / buckets;
        let end = ((i + 1) * samples.len() / buckets)
            .max(start + 1)
            .min(samples.len());
        let slice = &samples[start..end];
        let sum_sq: f64 = slice
            .iter()
            .map(|&s| {
                let n = f64::from(s) / 32768.0;
                n * n
            })
            .sum();
        let value = (sum_sq / slice.len() as f64).sqrt();
        if value > peak {
            peak = value;
        }
        rms.push(value);
    }
    if peak <= f64::EPSILON {
        return vec![0; buckets];
    }
    rms.into_iter()
        .map(|v| ((v / peak) * 255.0).round().clamp(0.0, 255.0) as u8)
        .collect()
}

/// Standard non-reflected Ogg CRC-32 (polynomial `0x04C11DB7`, init 0, xorout 0).
pub(crate) fn ogg_crc(data: &[u8]) -> u32 {
    let mut crc: u32 = 0;
    for &byte in data {
        crc ^= u32::from(byte) << 24;
        for _ in 0..8 {
            if (crc & 0x8000_0000) != 0 {
                crc = (crc << 1) ^ 0x04C1_1DB7;
            } else {
                crc <<= 1;
            }
        }
    }
    crc
}

/// Append one Ogg page containing `packets`.
fn write_ogg_page(
    out: &mut Vec<u8>,
    header_type: u8,
    granule_position: u64,
    serial: u32,
    sequence: u32,
    packets: &[Vec<u8>],
) {
    let mut segments = Vec::new();
    let mut payload_len = 0usize;
    for packet in packets {
        payload_len += packet.len();
        let mut remaining = packet.len();
        while remaining >= 255 {
            segments.push(255u8);
            remaining -= 255;
        }
        segments.push(remaining as u8);
    }
    debug_assert!(segments.len() <= 255);

    let page_start = out.len();
    out.reserve(27 + segments.len() + payload_len);
    out.extend_from_slice(b"OggS");
    out.push(0); // stream_structure_version
    out.push(header_type);
    out.extend_from_slice(&granule_position.to_le_bytes());
    out.extend_from_slice(&serial.to_le_bytes());
    out.extend_from_slice(&sequence.to_le_bytes());
    out.extend_from_slice(&0u32.to_le_bytes()); // CRC placeholder
    out.push(segments.len() as u8);
    out.extend_from_slice(&segments);
    for packet in packets {
        out.extend_from_slice(packet);
    }
    let crc = ogg_crc(&out[page_start..]);
    out[page_start + 22..page_start + 26].copy_from_slice(&crc.to_le_bytes());
}

fn packet_segment_count(packet_len: usize) -> usize {
    packet_len / 255 + 1
}

/// Encode mono `i16` PCM samples at `sample_rate` into an RFC 7845 Ogg Opus stream.
pub fn encode_ogg_opus(
    pcm: &[i16],
    sample_rate: u32,
) -> Result<EncodedVoiceMessage, VoiceMessageError> {
    if !(8_000..=192_000).contains(&sample_rate) {
        return Err(VoiceMessageError::InvalidSampleRate(sample_rate));
    }
    if pcm.is_empty() {
        return Err(VoiceMessageError::EmptyInput);
    }
    let max_input = (MAX_VOICE_DURATION_SECS * f64::from(sample_rate)).ceil() as usize;
    if pcm.len() > max_input {
        return Err(VoiceMessageError::TooLong);
    }

    let pcm_48k = resample_to_48k(pcm, sample_rate);
    let max_48k = (MAX_VOICE_DURATION_SECS * f64::from(VOICE_SAMPLE_RATE)).ceil() as usize;
    if pcm_48k.len() > max_48k {
        return Err(VoiceMessageError::TooLong);
    }
    let duration_secs = pcm_48k.len() as f64 / f64::from(VOICE_SAMPLE_RATE);
    let waveform = compute_waveform(&pcm_48k, MAX_WAVEFORM_BUCKETS);

    let mut encoder = Encoder::new(VOICE_SAMPLE_RATE, Channels::Mono, Application::Voip)
        .map_err(|e| VoiceMessageError::Codec(e.to_string()))?;
    encoder
        .set_bitrate(Bitrate::Bits(VOICE_BITRATE_BPS))
        .map_err(|e| VoiceMessageError::Codec(e.to_string()))?;
    let pre_skip = encoder
        .get_lookahead()
        .map_err(|e| VoiceMessageError::Codec(e.to_string()))?
        .clamp(0, u16::MAX as i32) as u16;

    let mut ogg = Vec::new();
    let mut sequence = 0u32;

    // Page 0: OpusHead (BOS)
    let mut opus_head = Vec::with_capacity(19);
    opus_head.extend_from_slice(b"OpusHead");
    opus_head.push(1); // version
    opus_head.push(1); // channels (mono)
    opus_head.extend_from_slice(&pre_skip.to_le_bytes());
    opus_head.extend_from_slice(&sample_rate.to_le_bytes());
    opus_head.extend_from_slice(&0i16.to_le_bytes()); // output gain
    opus_head.push(0); // channel mapping family 0
    write_ogg_page(&mut ogg, 0x02, 0, OGG_SERIAL, sequence, &[opus_head]);
    sequence += 1;

    // Page 1: OpusTags
    let vendor = b"PaneCord";
    let mut opus_tags = Vec::with_capacity(16 + vendor.len());
    opus_tags.extend_from_slice(b"OpusTags");
    opus_tags.extend_from_slice(&(vendor.len() as u32).to_le_bytes());
    opus_tags.extend_from_slice(vendor);
    opus_tags.extend_from_slice(&0u32.to_le_bytes()); // comment count
    write_ogg_page(&mut ogg, 0x00, 0, OGG_SERIAL, sequence, &[opus_tags]);
    sequence += 1;

    // Audio packets (pad final frame and flush encoder lookahead)
    let total_with_preskip = pcm_48k.len() + usize::from(pre_skip);
    let total_frames = total_with_preskip.div_ceil(FRAME_SAMPLES).max(1);
    let mut packets: Vec<Vec<u8>> = Vec::with_capacity(total_frames);
    let mut frame_buf = [0i16; FRAME_SAMPLES];
    let mut encode_buf = [0u8; MAX_PACKET_BYTES];

    for frame_idx in 0..total_frames {
        let start = frame_idx * FRAME_SAMPLES;
        frame_buf.fill(0);
        if start < pcm_48k.len() {
            let end = (start + FRAME_SAMPLES).min(pcm_48k.len());
            frame_buf[..end - start].copy_from_slice(&pcm_48k[start..end]);
        }
        let encoded_len = encoder
            .encode(&frame_buf, &mut encode_buf)
            .map_err(|e| VoiceMessageError::Codec(e.to_string()))?;
        packets.push(encode_buf[..encoded_len].to_vec());
    }

    let final_granule = total_with_preskip as u64;
    let mut page_packets: Vec<Vec<u8>> = Vec::new();
    let mut page_segments = 0usize;
    let mut running_granule = 0u64;

    let last_idx = packets.len() - 1;
    for (idx, packet) in packets.into_iter().enumerate() {
        let segs = packet_segment_count(packet.len());
        if !page_packets.is_empty() && (page_segments + segs > 255 || page_packets.len() >= 25) {
            write_ogg_page(
                &mut ogg,
                0x00,
                running_granule,
                OGG_SERIAL,
                sequence,
                &page_packets,
            );
            sequence += 1;
            page_packets.clear();
            page_segments = 0;
        }
        running_granule += FRAME_SAMPLES as u64;
        page_segments += segs;
        page_packets.push(packet);

        if idx == last_idx {
            write_ogg_page(
                &mut ogg,
                0x04, // EOS
                final_granule,
                OGG_SERIAL,
                sequence,
                &page_packets,
            );
        }
    }

    Ok(EncodedVoiceMessage {
        ogg_bytes: ogg,
        duration_secs,
        waveform,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use songbird::driver::opus::Decoder;

    struct ParsedPage {
        header_type: u8,
        granule: u64,
        sequence: u32,
        crc_ok: bool,
        packets: Vec<Vec<u8>>,
    }

    fn parse_ogg(bytes: &[u8]) -> Vec<ParsedPage> {
        let mut pages = Vec::new();
        let mut pos = 0;
        while pos < bytes.len() {
            assert_eq!(&bytes[pos..pos + 4], b"OggS");
            assert_eq!(bytes[pos + 4], 0);
            let header_type = bytes[pos + 5];
            let granule = u64::from_le_bytes(bytes[pos + 6..pos + 14].try_into().unwrap());
            let sequence = u32::from_le_bytes(bytes[pos + 18..pos + 22].try_into().unwrap());
            let stored_crc = u32::from_le_bytes(bytes[pos + 22..pos + 26].try_into().unwrap());
            let seg_count = usize::from(bytes[pos + 26]);
            let segs = &bytes[pos + 27..pos + 27 + seg_count];
            let body_len: usize = segs.iter().map(|&b| usize::from(b)).sum();
            let page_end = pos + 27 + seg_count + body_len;

            let mut page_copy = bytes[pos..page_end].to_vec();
            page_copy[22..26].fill(0);
            let computed_crc = ogg_crc(&page_copy);

            let mut body_pos = pos + 27 + seg_count;
            let mut packets = Vec::new();
            let mut current = Vec::new();
            for &seg in segs {
                current.extend_from_slice(&bytes[body_pos..body_pos + usize::from(seg)]);
                body_pos += usize::from(seg);
                if seg < 255 {
                    packets.push(std::mem::take(&mut current));
                }
            }
            assert!(current.is_empty());

            pages.push(ParsedPage {
                header_type,
                granule,
                sequence,
                crc_ok: stored_crc == computed_crc,
                packets,
            });
            pos = page_end;
        }
        pages
    }

    fn sine_wave(freq_hz: f64, sample_rate: u32, duration_secs: f64) -> Vec<i16> {
        let count = (f64::from(sample_rate) * duration_secs).round() as usize;
        (0..count)
            .map(|i| {
                let t = i as f64 / f64::from(sample_rate);
                ((2.0 * std::f64::consts::PI * freq_hz * t).sin() * 16_000.0) as i16
            })
            .collect()
    }

    #[test]
    fn encodes_synthetic_sine_into_valid_decodable_ogg_opus() {
        let pcm = sine_wave(440.0, VOICE_SAMPLE_RATE, 0.5);
        let encoded = encode_ogg_opus(&pcm, VOICE_SAMPLE_RATE).unwrap();

        assert!((encoded.duration_secs - 0.5).abs() < 1e-6);
        assert_eq!(encoded.waveform.len(), MAX_WAVEFORM_BUCKETS);
        assert!(encoded.waveform.iter().any(|&v| v > 200));

        let pages = parse_ogg(&encoded.ogg_bytes);
        assert!(pages.len() >= 3);
        for (i, page) in pages.iter().enumerate() {
            assert!(page.crc_ok, "CRC mismatch on page {i}");
            assert_eq!(page.sequence, i as u32);
        }
        assert_eq!(pages[0].header_type, 0x02);
        assert_eq!(pages[0].granule, 0);
        assert!(pages[0].packets[0].starts_with(b"OpusHead"));
        assert_eq!(pages[0].packets[0].len(), 19);
        assert_eq!(pages[0].packets[0][9], 1); // mono
        let pre_skip = u16::from_le_bytes(pages[0].packets[0][10..12].try_into().unwrap());

        assert_eq!(pages[1].header_type, 0x00);
        assert_eq!(pages[1].granule, 0);
        assert!(pages[1].packets[0].starts_with(b"OpusTags"));

        let last = pages.last().unwrap();
        assert_eq!(last.header_type, 0x04);
        assert_eq!(last.granule, u64::from(pre_skip) + pcm.len() as u64);

        // Decode every audio packet with libopus to prove stream validity.
        let mut decoder = Decoder::new(VOICE_SAMPLE_RATE, Channels::Mono).unwrap();
        let mut decoded_samples = Vec::new();
        let mut out = [0i16; FRAME_SAMPLES];
        for page in &pages[2..] {
            for packet in &page.packets {
                let n = decoder.decode(packet, &mut out, false).unwrap();
                decoded_samples.extend_from_slice(&out[..n]);
            }
        }
        assert!(decoded_samples.len() >= pcm.len());
        let energy: f64 = decoded_samples[usize::from(pre_skip)..usize::from(pre_skip) + pcm.len()]
            .iter()
            .map(|&s| f64::from(s).abs())
            .sum();
        assert!(energy > 1_000_000.0, "decoded signal should carry the tone");
    }

    #[test]
    fn silence_produces_zero_waveform_without_nan() {
        let pcm = vec![0i16; VOICE_SAMPLE_RATE as usize / 5];
        let encoded = encode_ogg_opus(&pcm, VOICE_SAMPLE_RATE).unwrap();
        assert!(encoded.waveform.iter().all(|&b| b == 0));
        assert!(encoded.duration_secs.is_finite());
        assert!((encoded.duration_secs - 0.2).abs() < 1e-6);
    }

    #[test]
    fn resamples_non_48k_input_to_matching_duration() {
        let pcm = sine_wave(440.0, 44_100, 0.25);
        let encoded = encode_ogg_opus(&pcm, 44_100).unwrap();
        assert!((encoded.duration_secs - 0.25).abs() < 0.001);
        let pages = parse_ogg(&encoded.ogg_bytes);
        assert!(pages.iter().all(|p| p.crc_ok));
        assert_eq!(pages.last().unwrap().header_type, 0x04);
    }

    #[test]
    fn rejects_empty_invalid_rate_and_oversized_input() {
        assert_eq!(
            encode_ogg_opus(&[], VOICE_SAMPLE_RATE),
            Err(VoiceMessageError::EmptyInput)
        );
        assert_eq!(
            encode_ogg_opus(&[0; 10], 0),
            Err(VoiceMessageError::InvalidSampleRate(0))
        );
        assert_eq!(
            encode_ogg_opus(&[0; 10], 4_000),
            Err(VoiceMessageError::InvalidSampleRate(4_000))
        );
        let too_long = vec![0i16; VOICE_SAMPLE_RATE as usize * 301];
        assert_eq!(
            encode_ogg_opus(&too_long, VOICE_SAMPLE_RATE),
            Err(VoiceMessageError::TooLong)
        );
    }
}
