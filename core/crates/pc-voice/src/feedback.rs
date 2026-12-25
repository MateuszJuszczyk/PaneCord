//! Sender-side RTCP feedback: PLI, FIR, NACK and REMB. See docs/voice-feedback.md.
//!
//! A receiver can ask for a keyframe, ask for missing packets, and report the loss and
//! bitrate it measured. This module builds those requests and reads them back out of a
//! compound packet the caller has already authenticated. Nothing here estimates anything:
//! every field is what the peer put on the wire.

/// The largest compound packet this module will read. A voice peer does not send more.
pub const MAX_COMPOUND_BYTES: usize = 1_200;
/// How many sequence numbers one parsed NACK may name. A peer that asks for more is
/// truncated rather than trusted.
pub const MAX_NACKS: usize = 128;

/// Sender report.
const SR: u8 = 200;
/// Receiver report.
const RR: u8 = 201;
/// Generic RTP feedback: NACK.
const RTPFB: u8 = 205;
/// Payload-specific feedback: PLI, FIR, REMB.
const PSFB: u8 = 206;
/// Picture loss indication.
const FMT_PLI: u8 = 1;
/// Full intra request.
const FMT_FIR: u8 = 4;
/// Generic NACK.
const FMT_NACK: u8 = 1;
/// Receiver estimated maximum bitrate.
const FMT_REMB: u8 = 15;

/// What a peer asked for, and what it measured.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Feedback {
    /// The highest fraction lost any report block named for our SSRC, in 1/256 units.
    pub loss: Option<u8>,
    /// Whether the peer asked for a keyframe, by PLI or by FIR.
    pub keyframe: bool,
    /// The sequence numbers the peer asked for, in the order it named them.
    pub nacks: Vec<u16>,
    /// The lowest bitrate any REMB named for our SSRC, in bits per second.
    pub bitrate: Option<u64>,
}

/// A picture loss indication: the peer cannot decode and needs a keyframe.
pub fn pli(sender: u32, media: u32) -> [u8; 12] {
    let mut packet = [0u8; 12];
    packet[0] = 0x80 | FMT_PLI;
    packet[1] = PSFB;
    packet[2..4].copy_from_slice(&2u16.to_be_bytes());
    packet[4..8].copy_from_slice(&sender.to_be_bytes());
    packet[8..12].copy_from_slice(&media.to_be_bytes());
    packet
}

/// A full intra request. `sequence` is the command sequence number, which the peer echoes
/// back so a repeated request is not mistaken for a new one.
pub fn fir(sender: u32, media: u32, sequence: u8) -> [u8; 20] {
    let mut packet = [0u8; 20];
    packet[0] = 0x80 | FMT_FIR;
    packet[1] = PSFB;
    packet[2..4].copy_from_slice(&4u16.to_be_bytes());
    packet[4..8].copy_from_slice(&sender.to_be_bytes());
    packet[8..12].copy_from_slice(&media.to_be_bytes());
    packet[12..16].copy_from_slice(&media.to_be_bytes());
    packet[16] = sequence;
    packet
}

/// Rate-limits keyframe requests. A keyframe takes time to produce, so a receiver that
/// asked on every lost frame would only add load to a link that is already struggling.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct KeyframeRequests {
    last: Option<u64>,
    interval: u64,
}

impl Default for KeyframeRequests {
    fn default() -> Self {
        Self {
            last: None,
            interval: Self::DEFAULT_INTERVAL_MS,
        }
    }
}

impl KeyframeRequests {
    /// The default gap between two requests.
    pub const DEFAULT_INTERVAL_MS: u64 = 500;

    pub fn new() -> Self {
        Self::default()
    }

    /// Set the gap between two requests. Zero means every call is allowed, which is only
    /// useful in a test.
    pub fn set_interval(&mut self, interval: u64) {
        self.interval = interval;
    }

    /// Whether a request may be sent now. A permitted request starts the next interval, so
    /// a caller that asks twice in a row is refused the second time.
    pub fn request(&mut self, now: u64) -> bool {
        if self
            .last
            .is_some_and(|last| now.saturating_sub(last) < self.interval)
        {
            return false;
        }
        self.last = Some(now);
        true
    }

    /// Forget the last request, for instance after the call renegotiated.
    pub fn reset(&mut self) {
        self.last = None;
    }
}

/// Steps the outgoing video bitrate down on loss and back up once the link is clean, between
/// a floor and the announced quality. A recent REMB estimate caps it.
///
/// Transport-wide congestion control is not read: it needs an RTP header extension this client
/// does not send, so no such feedback is ever produced for it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct BitrateController {
    min: u32,
    max: u32,
    target: u32,
    remb: Option<(u64, u32)>,
    last_step: Option<u64>,
}

impl BitrateController {
    /// Fraction lost, in 1/256, from which the rate steps down (about 10%).
    const HEAVY_LOSS: u8 = 26;
    /// Fraction lost up to which the rate may step up (about 2%).
    const CLEAN_LOSS: u8 = 5;
    /// The shortest gap between two steps.
    pub const STEP_MS: u64 = 1_000;
    /// How long a REMB estimate keeps capping the rate.
    pub const REMB_MS: u64 = 5_000;
    const FLOOR: u32 = 150_000;

    /// A controller starting at `max`, the announced bitrate.
    pub fn new(max: u32) -> Self {
        Self {
            min: (max / 10).max(Self::FLOOR).min(max),
            max,
            target: max,
            remb: None,
            last_step: None,
        }
    }

    pub fn target(&self) -> u32 {
        self.target
    }

    /// Apply one report about our video at `now` milliseconds.
    pub fn apply(&mut self, now: u64, feedback: &Feedback) {
        if let Some(estimate) = feedback.bitrate {
            self.remb = Some((now, u32::try_from(estimate).unwrap_or(u32::MAX)));
        }
        let due = self
            .last_step
            .is_none_or(|last| now.saturating_sub(last) >= Self::STEP_MS);
        if let Some(loss) = feedback.loss
            && due
        {
            let target = u64::from(self.target);
            let next = if loss >= Self::HEAVY_LOSS {
                Some(target * (512 - u64::from(loss)) / 512)
            } else if loss <= Self::CLEAN_LOSS && self.target < self.max {
                Some(target * 108 / 100)
            } else {
                None
            };
            if let Some(next) = next {
                self.target = u32::try_from(next).unwrap_or(u32::MAX);
                self.last_step = Some(now);
            }
        }
        let ceiling = self
            .remb
            .filter(|&(at, _)| now.saturating_sub(at) < Self::REMB_MS)
            .map_or(self.max, |(_, estimate)| estimate.min(self.max));
        self.target = self.target.min(ceiling).max(self.min);
    }
}

/// Read the feedback a peer sent about `video_ssrc` out of a compound packet the caller
/// has already authenticated.
///
/// A malformed packet anywhere in the compound discards all of it, including the packets
/// before it: a truncated tail must not leave half the feedback applied.
pub fn parse_feedback(compound: &[u8], video_ssrc: u32) -> Option<Feedback> {
    if video_ssrc == 0 || compound.len() > MAX_COMPOUND_BYTES {
        return None;
    }
    let mut feedback = Feedback::default();
    let mut remaining = compound;
    while !remaining.is_empty() {
        if remaining.len() < 4 || remaining[0] >> 6 != 2 || !(192..=223).contains(&remaining[1]) {
            return None;
        }
        let size = (usize::from(u16::from_be_bytes([remaining[2], remaining[3]])) + 1) * 4;
        if size > remaining.len() {
            return None;
        }
        let mut content = &remaining[..size];
        if content[0] & 0x20 != 0 {
            let padding = usize::from(content[size - 1]);
            // Padding is only legal on the last packet, and must leave the header intact.
            if size != remaining.len() || padding == 0 || padding > size - 4 {
                return None;
            }
            content = &content[..size - padding];
        }
        let count = content[0] & 0x1f;
        match content[1] {
            SR | RR => {
                let start = if content[1] == SR { 28 } else { 8 };
                let end = start + usize::from(count) * 24;
                if content.len() < end || !content.len().is_multiple_of(4) {
                    return None;
                }
                for block in content[start..end].as_chunks::<24>().0 {
                    if block[..4] == video_ssrc.to_be_bytes() {
                        feedback.loss =
                            Some(feedback.loss.map_or(block[4], |loss| loss.max(block[4])));
                    }
                }
            }
            RTPFB | PSFB => {
                if content.len() < 12 || !content.len().is_multiple_of(4) {
                    return None;
                }
                let matching = content[8..12] == video_ssrc.to_be_bytes();
                match (content[1], count) {
                    (PSFB, FMT_PLI) => {
                        if content.len() != 12 {
                            return None;
                        }
                        feedback.keyframe |= matching;
                    }
                    (PSFB, FMT_FIR) => {
                        // One 8-byte entry per SSRC to refresh: SSRC, sequence, reserved.
                        if content.len() < 20 || !(content.len() - 12).is_multiple_of(8) {
                            return None;
                        }
                        for entry in content[12..].as_chunks::<8>().0 {
                            if entry[..4] == video_ssrc.to_be_bytes() {
                                feedback.keyframe = true;
                            }
                        }
                    }
                    (RTPFB, FMT_NACK) => {
                        // A NACK with no entry names nothing, so it is malformed.
                        if content.len() == 12 {
                            return None;
                        }
                        if matching {
                            for entry in content[12..].as_chunks::<4>().0 {
                                let picture = u16::from_be_bytes([entry[0], entry[1]]);
                                let mask = u16::from_be_bytes([entry[2], entry[3]]);
                                for offset in 0..=16u16 {
                                    if offset == 0 || mask & (1 << (offset - 1)) != 0 {
                                        let sequence = picture.wrapping_add(offset);
                                        if feedback.nacks.len() < MAX_NACKS
                                            && !feedback.nacks.contains(&sequence)
                                        {
                                            feedback.nacks.push(sequence);
                                        }
                                    }
                                }
                            }
                        }
                    }
                    (PSFB, FMT_REMB) if content.get(12..16) == Some(b"REMB") => {
                        if content.len() < 20 || content.len() != 20 + usize::from(content[16]) * 4
                        {
                            return None;
                        }
                        let exponent = u32::from(content[17] >> 2);
                        let mantissa = (u32::from(content[17] & 3) << 16)
                            | (u32::from(content[18]) << 8)
                            | u32::from(content[19]);
                        let bitrate = if mantissa == 0 {
                            0
                        } else {
                            if exponent >= 32 || mantissa > (u32::MAX >> exponent) {
                                return None;
                            }
                            u64::from(mantissa << exponent)
                        };
                        if content[20..]
                            .as_chunks::<4>()
                            .0
                            .iter()
                            .any(|ssrc| *ssrc == video_ssrc.to_be_bytes())
                        {
                            feedback.bitrate =
                                Some(feedback.bitrate.map_or(bitrate, |old| old.min(bitrate)));
                        }
                    }
                    _ => {}
                }
            }
            _ => {}
        }
        remaining = &remaining[size..];
    }
    Some(feedback)
}

#[cfg(test)]
mod tests {
    use super::*;

    const MEDIA: u32 = 42;

    /// A receiver report carrying one block for `ssrc` with `fraction` lost.
    fn receiver_report(ssrc: u32, fraction: u8) -> Vec<u8> {
        let mut packet = vec![0x81, RR, 0, 7, 0, 0, 0, 9];
        packet.extend_from_slice(&ssrc.to_be_bytes());
        packet.push(fraction);
        packet.extend_from_slice(&[0; 19]);
        packet
    }

    #[test]
    fn a_picture_loss_indication_asks_for_a_keyframe() {
        let packet = pli(9, MEDIA);
        assert_eq!(packet, [0x81, 206, 0, 2, 0, 0, 0, 9, 0, 0, 0, 42]);
        let feedback = parse_feedback(&packet, MEDIA).unwrap();
        assert!(feedback.keyframe);
        assert_eq!(feedback.nacks, Vec::<u16>::new());
        assert_eq!(feedback.loss, None);
        // A request for another stream is not a request for ours.
        assert!(!parse_feedback(&packet, 43).unwrap().keyframe);
    }

    #[test]
    fn a_full_intra_request_asks_for_a_keyframe() {
        let packet = fir(9, MEDIA, 7);
        assert_eq!(packet.len(), 20);
        assert_eq!(packet[0], 0x84);
        assert_eq!(packet[2..4], [0, 4]);
        assert_eq!(packet[16], 7);
        assert!(parse_feedback(&packet, MEDIA).unwrap().keyframe);
        assert!(!parse_feedback(&packet, 43).unwrap().keyframe);
    }

    #[test]
    fn a_nack_names_the_picture_and_every_bit_of_its_mask() {
        let packet = [0x81, 205, 0, 3, 0, 0, 0, 9, 0, 0, 0, 42, 0, 100, 0, 5];
        let feedback = parse_feedback(&packet, MEDIA).unwrap();
        assert_eq!(feedback.nacks, [100, 101, 103]);
        assert!(!feedback.keyframe);
        // The same request for another stream names nothing.
        assert!(parse_feedback(&packet, 43).unwrap().nacks.is_empty());
    }

    #[test]
    fn a_nack_without_an_entry_is_malformed() {
        let packet = [0x81, 205, 0, 2, 0, 0, 0, 9, 0, 0, 0, 42];
        assert!(parse_feedback(&packet, MEDIA).is_none());
    }

    #[test]
    fn a_receiver_report_contributes_the_highest_fraction_lost() {
        let mut compound = receiver_report(MEDIA, 64);
        compound.extend_from_slice(&pli(9, MEDIA));
        let feedback = parse_feedback(&compound, MEDIA).unwrap();
        assert_eq!(feedback.loss, Some(64));
        assert!(feedback.keyframe);
        // A block for another stream is not our loss.
        let other = receiver_report(43, 200);
        assert_eq!(parse_feedback(&other, MEDIA).unwrap().loss, None);
    }

    #[test]
    fn a_remb_contributes_the_lowest_bitrate_named_for_us() {
        let mut packet = vec![0x8f, PSFB, 0, 5, 0, 0, 0, 9, 0, 0, 0, 42];
        packet.extend_from_slice(b"REMB");
        packet.push(1);
        // 250_000 << 2 = 1_000_000 bits per second.
        packet.extend_from_slice(&[0x0b, 0xd0, 0x90]);
        packet.extend_from_slice(&MEDIA.to_be_bytes());
        assert_eq!(packet.len(), 24);
        let feedback = parse_feedback(&packet, MEDIA).unwrap();
        assert_eq!(feedback.bitrate, Some(1_000_000));
        // A REMB that does not name our SSRC says nothing about us.
        let mut other = packet.clone();
        other[20..24].copy_from_slice(&43u32.to_be_bytes());
        assert_eq!(parse_feedback(&other, MEDIA).unwrap().bitrate, None);
    }

    #[test]
    fn a_truncated_trailing_packet_discards_the_whole_compound() {
        let mut compound = pli(9, MEDIA).to_vec();
        compound.extend_from_slice(&[0x80, RR, 0]);
        assert!(parse_feedback(&compound, MEDIA).is_none());
        // A packet whose length field runs past the buffer is malformed too.
        assert!(parse_feedback(&[0x81, 206, 0, 9, 0, 0, 0, 9], MEDIA).is_none());
        // So is a version other than two.
        assert!(parse_feedback(&[0x41, 206, 0, 2, 0, 0, 0, 9, 0, 0, 0, 42], MEDIA).is_none());
    }

    #[test]
    fn padding_is_only_legal_on_the_last_packet() {
        // A PLI padded to 16 bytes: the last byte says four bytes of padding.
        let padded = [0xa1, 206, 0, 3, 0, 0, 0, 9, 0, 0, 0, 42, 0, 0, 0, 4];
        assert!(parse_feedback(&padded, MEDIA).unwrap().keyframe);
        // Padding on a packet that is not last is malformed.
        let mut compound = padded.to_vec();
        compound.extend_from_slice(&pli(9, MEDIA));
        assert!(parse_feedback(&compound, MEDIA).is_none());
        // A padding count larger than the packet is malformed.
        let mut oversized = padded;
        oversized[15] = 200;
        assert!(parse_feedback(&oversized, MEDIA).is_none());
    }

    #[test]
    fn loss_steps_the_bitrate_down_to_a_floor_and_clean_reports_step_it_back() {
        let lossy = Feedback {
            loss: Some(128),
            ..Feedback::default()
        };
        let clean = Feedback {
            loss: Some(0),
            ..Feedback::default()
        };
        let mut rate = BitrateController::new(2_000_000);
        rate.apply(0, &lossy);
        assert_eq!(rate.target(), 1_500_000);
        rate.apply(100, &lossy);
        assert_eq!(rate.target(), 1_500_000, "one step per interval");
        for second in 1..30 {
            rate.apply(second * 1_000, &lossy);
        }
        assert_eq!(rate.target(), 200_000);
        rate.apply(30_000, &clean);
        assert_eq!(rate.target(), 216_000);
        for second in 31..90 {
            rate.apply(second * 1_000, &clean);
        }
        assert_eq!(rate.target(), 2_000_000);
    }

    #[test]
    fn a_remb_estimate_caps_the_bitrate_until_it_goes_stale() {
        let mut rate = BitrateController::new(2_000_000);
        let remb = Feedback {
            bitrate: Some(500_000),
            ..Feedback::default()
        };
        let clean = Feedback {
            loss: Some(0),
            ..Feedback::default()
        };
        rate.apply(0, &remb);
        assert_eq!(rate.target(), 500_000);
        rate.apply(1_000, &clean);
        assert_eq!(rate.target(), 500_000);
        rate.apply(BitrateController::REMB_MS, &clean);
        assert_eq!(rate.target(), 540_000);
    }

    #[test]
    fn keyframe_requests_are_rate_limited() {
        let mut requests = KeyframeRequests::new();
        assert!(requests.request(0));
        assert!(!requests.request(1));
        assert!(!requests.request(KeyframeRequests::DEFAULT_INTERVAL_MS - 1));
        assert!(requests.request(KeyframeRequests::DEFAULT_INTERVAL_MS));
        requests.reset();
        assert!(requests.request(KeyframeRequests::DEFAULT_INTERVAL_MS + 1));
        let mut open = KeyframeRequests::new();
        open.set_interval(0);
        assert!(open.request(5));
        assert!(open.request(5));
    }

    #[test]
    fn a_zero_ssrc_or_an_oversized_compound_is_refused() {
        assert!(parse_feedback(&pli(9, MEDIA), 0).is_none());
        assert!(parse_feedback(&[], MEDIA).is_some());
        assert!(parse_feedback(&vec![0; MAX_COMPOUND_BYTES + 1], MEDIA).is_none());
    }

    #[test]
    fn a_peer_cannot_ask_for_more_than_the_nack_ceiling() {
        // 128 entries of 17 numbers each is far past the ceiling.
        let mut packet = vec![0x81, 205, 0, 0, 0, 0, 0, 9, 0, 0, 0, 42];
        for index in 0..128u16 {
            packet.extend_from_slice(&(index * 17).to_be_bytes());
            packet.extend_from_slice(&0xffffu16.to_be_bytes());
        }
        let words = (packet.len() / 4 - 1) as u16;
        packet[2..4].copy_from_slice(&words.to_be_bytes());
        let feedback = parse_feedback(&packet, MEDIA).unwrap();
        assert_eq!(feedback.nacks.len(), MAX_NACKS);
    }
}
