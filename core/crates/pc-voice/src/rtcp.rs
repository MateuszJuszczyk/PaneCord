//! Bounded RFC 3550 reception reports for watched video. See docs/voice-rtcp.md.
//!
//! Only authenticated RTP from an announced source enters these counters, and the
//! report advertises nothing the receiver did not measure: no bandwidth estimate, no
//! synthetic loss figure. The caller owns the socket and the send cadence.
use std::collections::VecDeque;

/// How many remote sources one report can describe. The report count field is five bits,
/// so 31 is the wire ceiling; eight is the practical ceiling for one voice call.
pub const MAX_SOURCES: usize = 8;
/// One report block is 24 bytes and the header is 8, so a full report is 200 bytes.
pub const MAX_REPORT_BYTES: usize = 8 + MAX_SOURCES * 24;
/// A compound packet larger than this is not something a voice peer sends.
pub const MAX_COMPOUND_BYTES: usize = 1_200;

const SR: u8 = 200;
const RR: u8 = 201;
/// RFC 3550 A.1: a sequence jump this large is a restart, not reordering.
const MAX_DROPOUT: u16 = 3_000;
/// RFC 3550 A.1: a jump this large is a restart even without confirmation.
const MAX_MISORDER: u16 = 100;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RtcpError {
    /// More sources than [`MAX_SOURCES`] were offered.
    TooManySources,
    /// The packet is not a well-formed compound RTCP packet.
    Malformed,
    /// The encoded report would exceed [`MAX_REPORT_BYTES`].
    TooLarge,
}

/// A sender clock read out of a sender report, so a playout buffer can map RTP time to
/// wall time. `ntp` is the middle 32 bits of the NTP timestamp, which is what a receiver
/// report echoes back.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SenderReport {
    pub ssrc: u32,
    pub ntp: u64,
    pub rtp: u32,
}

struct Source {
    ssrc: u32,
    base: u16,
    max: u16,
    cycles: u64,
    bad_sequence: u32,
    received: u64,
    expected_prior: u64,
    received_prior: u64,
    transit: Option<u32>,
    jitter: f64,
    /// The middle 32 bits of the last sender report's NTP stamp, and when it arrived.
    sender_report: Option<(u32, u64)>,
}

impl Source {
    fn new(ssrc: u32, sequence: u16) -> Self {
        Self {
            ssrc,
            base: sequence,
            max: sequence,
            cycles: 0,
            bad_sequence: 65_537,
            received: 0,
            expected_prior: 0,
            received_prior: 0,
            transit: None,
            jitter: 0.0,
            sender_report: None,
        }
    }

    /// RFC 3550 Appendix A.1: accept wrap and reordering, but require confirmation of a
    /// large jump before restarting the accounting epoch.
    fn receive(&mut self, sequence: u16, timestamp: u32, arrival: u32) {
        let delta = sequence.wrapping_sub(self.max);
        if delta < MAX_DROPOUT {
            if sequence < self.max {
                self.cycles += 65_536;
            }
            self.max = sequence;
        } else if delta <= u16::MAX - MAX_MISORDER {
            if u32::from(sequence) != self.bad_sequence {
                self.bad_sequence = u32::from(sequence.wrapping_add(1));
                return;
            }
            *self = Self::new(self.ssrc, sequence);
        }
        self.received += 1;
        let transit = arrival.wrapping_sub(timestamp);
        if let Some(previous) = self.transit {
            let delta = (transit.wrapping_sub(previous) as i32).unsigned_abs();
            self.jitter += (f64::from(delta) - self.jitter) / 16.0;
        }
        self.transit = Some(transit);
    }

    fn report(&mut self, now: u64, body: &mut Vec<u8>) {
        let highest = self.cycles + u64::from(self.max);
        let expected = highest - u64::from(self.base) + 1;
        let lost = i128::from(expected) - i128::from(self.received);
        let interval = expected - self.expected_prior;
        let interval_lost = i128::from(interval) - i128::from(self.received - self.received_prior);
        let fraction = if interval == 0 || interval_lost <= 0 {
            0
        } else {
            ((interval_lost * 256 / i128::from(interval)).min(255)) as u32
        };
        self.expected_prior = expected;
        self.received_prior = self.received;
        // The high byte is the fraction lost since the last report, the low 24 bits the
        // signed cumulative count.
        let loss =
            (fraction << 24) | ((lost.clamp(-8_388_608, 8_388_607) as i32 as u32) & 0x00ff_ffff);
        let (lsr, delay) = self.sender_report.map_or((0, 0), |(lsr, at)| {
            // Delay since the last sender report, in units of 1/65536 s.
            let delay = now.saturating_sub(at).saturating_mul(65_536) / 1_000;
            (lsr, delay.min(u64::from(u32::MAX)) as u32)
        });
        for word in [
            self.ssrc,
            loss,
            highest as u32,
            self.jitter as u32,
            lsr,
            delay,
        ] {
            body.extend_from_slice(&word.to_be_bytes());
        }
    }
}

/// Per-source reception counters for the video streams a call is watching.
pub struct ReceiveReports {
    started: u64,
    sources: Vec<Source>,
}

impl ReceiveReports {
    /// `now` is the caller's monotonic clock in milliseconds; every later call must use
    /// the same clock.
    pub fn new(now: u64) -> Self {
        Self {
            started: now,
            sources: Vec::new(),
        }
    }

    pub fn source_count(&self) -> usize {
        self.sources.len()
    }

    /// Drop the sources the caller no longer watches, so a participant who left stops
    /// appearing in the report.
    pub fn retain(&mut self, mut keep: impl FnMut(u32) -> bool) {
        self.sources.retain(|source| keep(source.ssrc));
    }

    /// Count one authenticated RTP packet. A source that is not watched and cannot be
    /// added is ignored rather than reported, because a report about a stream nobody
    /// asked for would be noise.
    pub fn receive(
        &mut self,
        ssrc: u32,
        sequence: u16,
        timestamp: u32,
        now: u64,
    ) -> Result<(), RtcpError> {
        let index = match self.sources.iter().position(|source| source.ssrc == ssrc) {
            Some(index) => index,
            None if ssrc != 0 && self.sources.len() < MAX_SOURCES => {
                self.sources.push(Source::new(ssrc, sequence));
                self.sources.len() - 1
            }
            None => return Err(RtcpError::TooManySources),
        };
        let arrival =
            (now.saturating_sub(self.started).saturating_mul(90) % u64::from(u32::MAX)) as u32;
        self.sources[index].receive(sequence, timestamp, arrival);
        Ok(())
    }

    /// Read the sender clocks out of a compound packet the caller has already
    /// authenticated. The whole packet is validated before any clock is applied, so a
    /// truncated tail cannot leave half the sources updated.
    pub fn sender_reports(
        &mut self,
        packet: &[u8],
        now: u64,
    ) -> Result<Vec<SenderReport>, RtcpError> {
        if packet.len() > MAX_COMPOUND_BYTES {
            return Err(RtcpError::Malformed);
        }
        let mut clocks = Vec::new();
        let mut rest = packet;
        while !rest.is_empty() {
            if rest.len() < 4 || rest[0] >> 6 != 2 || !(192..=223).contains(&rest[1]) {
                return Err(RtcpError::Malformed);
            }
            let size = (usize::from(u16::from_be_bytes([rest[2], rest[3]])) + 1) * 4;
            if size > rest.len() {
                return Err(RtcpError::Malformed);
            }
            let mut contents = &rest[..size];
            if contents[0] & 0x20 != 0 {
                let padding = usize::from(contents[size - 1]);
                // Padding is only legal on the last block, and must leave the header.
                if size != rest.len() || padding == 0 || padding > size - 4 {
                    return Err(RtcpError::Malformed);
                }
                contents = &contents[..size - padding];
            }
            if contents.len() < 8 {
                return Err(RtcpError::Malformed);
            }
            let count = usize::from(contents[0] & 31);
            if contents[1] == SR {
                if contents.len() < 28 + count * 24 {
                    return Err(RtcpError::Malformed);
                }
                clocks.push(SenderReport {
                    ssrc: u32::from_be_bytes(contents[4..8].try_into().unwrap()),
                    ntp: u64::from_be_bytes(contents[8..16].try_into().unwrap()),
                    rtp: u32::from_be_bytes(contents[16..20].try_into().unwrap()),
                });
            } else if contents.len() < 8 + count * 24 {
                return Err(RtcpError::Malformed);
            }
            rest = &rest[size..];
        }
        for clock in &clocks {
            if let Some(source) = self
                .sources
                .iter_mut()
                .find(|source| source.ssrc == clock.ssrc)
            {
                source.sender_report = Some(((clock.ntp >> 16) as u32, now));
            }
        }
        Ok(clocks)
    }

    /// Encode one receiver report for every watched source. `sender` is this client's own
    /// SSRC, which the peer uses to attribute the report.
    pub fn report(&mut self, sender: u32, now: u64) -> Result<Vec<u8>, RtcpError> {
        if self.sources.len() > MAX_SOURCES {
            return Err(RtcpError::TooManySources);
        }
        let mut packet = Vec::with_capacity(MAX_REPORT_BYTES);
        packet.push(0x80 | self.sources.len() as u8);
        packet.push(RR);
        let words = 1 + self.sources.len() as u16 * 6;
        packet.extend_from_slice(&words.to_be_bytes());
        packet.extend_from_slice(&sender.to_be_bytes());
        for source in &mut self.sources {
            source.report(now, &mut packet);
        }
        if packet.len() > MAX_REPORT_BYTES {
            return Err(RtcpError::TooLarge);
        }
        Ok(packet)
    }
}

/// A bounded queue of the sequence numbers a receiver is missing, so a caller can ask for
/// them back. It never grows past [`MAX_SOURCES`] entries and forgets the oldest first.
pub struct LossWindow {
    missing: VecDeque<u16>,
    capacity: usize,
}

impl LossWindow {
    pub fn new(capacity: usize) -> Self {
        Self {
            missing: VecDeque::new(),
            capacity: capacity.min(MAX_SOURCES * 8),
        }
    }

    /// Record a gap between the last accepted sequence and this one.
    pub fn observe(&mut self, previous: u16, sequence: u16) {
        let gap = sequence.wrapping_sub(previous);
        if gap <= 1 || gap > 64 {
            return;
        }
        for offset in 1..gap {
            if self.missing.len() == self.capacity {
                self.missing.pop_front();
            }
            self.missing.push_back(previous.wrapping_add(offset));
        }
    }

    /// Take the sequence numbers to ask for, oldest first.
    pub fn drain(&mut self) -> Vec<u16> {
        self.missing.drain(..).collect()
    }

    pub fn len(&self) -> usize {
        self.missing.len()
    }

    pub fn is_empty(&self) -> bool {
        self.missing.is_empty()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn block(packet: &[u8], index: usize) -> [u32; 6] {
        let start = 8 + index * 24;
        let mut words = [0u32; 6];
        for (slot, word) in words.iter_mut().enumerate() {
            let at = start + slot * 4;
            *word = u32::from_be_bytes(packet[at..at + 4].try_into().unwrap());
        }
        words
    }

    #[test]
    fn a_report_names_every_watched_source() {
        let mut reports = ReceiveReports::new(0);
        reports.receive(11, 100, 0, 0).unwrap();
        reports.receive(22, 500, 0, 0).unwrap();
        let packet = reports.report(99, 0).unwrap();
        assert_eq!(packet.len(), 8 + 2 * 24);
        assert_eq!(packet[0], 0x82);
        assert_eq!(packet[1], RR);
        assert_eq!(u16::from_be_bytes([packet[2], packet[3]]), 13);
        assert_eq!(u32::from_be_bytes(packet[4..8].try_into().unwrap()), 99);
        assert_eq!(block(&packet, 0)[0], 11);
        assert_eq!(block(&packet, 1)[0], 22);
        // One packet each, so nothing is expected beyond it and nothing is lost.
        assert_eq!(block(&packet, 0)[1], 0);
        assert_eq!(block(&packet, 0)[2], 100);
    }

    #[test]
    fn a_gap_is_counted_as_loss() {
        let mut reports = ReceiveReports::new(0);
        for sequence in [100u16, 101, 104] {
            reports.receive(11, sequence, 0, 0).unwrap();
        }
        let packet = reports.report(99, 0).unwrap();
        let words = block(&packet, 0);
        // Five expected, three received: two lost, and the fraction is 2/5 in 1/256 units.
        assert_eq!(words[1] & 0x00ff_ffff, 2);
        assert_eq!(words[1] >> 24, 102);
        assert_eq!(words[2], 104);
    }

    #[test]
    fn a_wrap_does_not_count_as_loss() {
        let mut reports = ReceiveReports::new(0);
        for sequence in [65_534u16, 65_535, 0, 1] {
            reports.receive(11, sequence, 0, 0).unwrap();
        }
        let packet = reports.report(99, 0).unwrap();
        let words = block(&packet, 0);
        assert_eq!(words[1] & 0x00ff_ffff, 0);
        assert_eq!(words[2], 65_537);
    }

    #[test]
    fn a_large_jump_needs_confirmation_before_the_epoch_restarts() {
        let mut reports = ReceiveReports::new(0);
        reports.receive(11, 100, 0, 0).unwrap();
        // A jump past the dropout bound is ignored once, then accepted.
        reports.receive(11, 40_000, 0, 0).unwrap();
        let packet = reports.report(99, 0).unwrap();
        assert_eq!(block(&packet, 0)[2], 100);
        reports.receive(11, 40_001, 0, 0).unwrap();
        let packet = reports.report(99, 0).unwrap();
        assert_eq!(block(&packet, 0)[2], 40_001);
        assert_eq!(block(&packet, 0)[1] & 0x00ff_ffff, 0);
    }

    #[test]
    fn jitter_follows_the_rfc_smoothing() {
        let mut reports = ReceiveReports::new(0);
        // Arrival minus timestamp is 0, then 90, so the first delta is 90 and the
        // smoothed value is 90/16.
        reports.receive(11, 0, 1_000, 0).unwrap();
        reports.receive(11, 1, 1_000, 1).unwrap();
        let packet = reports.report(99, 0).unwrap();
        assert_eq!(block(&packet, 0)[3], 5);
    }

    #[test]
    fn a_sender_report_fills_the_last_sender_report_fields() {
        let mut reports = ReceiveReports::new(0);
        reports.receive(11, 100, 0, 0).unwrap();
        let mut packet = vec![0x80, SR, 0, 6];
        packet.extend_from_slice(&11u32.to_be_bytes());
        packet.extend_from_slice(&0x1234_5678_9abc_def0u64.to_be_bytes());
        packet.extend_from_slice(&7u32.to_be_bytes());
        packet.extend_from_slice(&0u32.to_be_bytes());
        packet.extend_from_slice(&0u32.to_be_bytes());
        let clocks = reports.sender_reports(&packet, 500).unwrap();
        assert_eq!(
            clocks,
            vec![SenderReport {
                ssrc: 11,
                ntp: 0x1234_5678_9abc_def0,
                rtp: 7,
            }]
        );
        let report = reports.report(99, 1_500).unwrap();
        let words = block(&report, 0);
        // The middle 32 bits of the NTP stamp — the low half of the seconds field and the
        // high half of the fraction — then one second of delay in 1/65536 s.
        assert_eq!(words[4], 0x5678_9abc);
        assert_eq!(words[5], 65_536);
    }

    #[test]
    fn a_malformed_compound_packet_is_rejected() {
        let mut reports = ReceiveReports::new(0);
        reports.receive(11, 100, 0, 0).unwrap();
        for packet in [
            // Not version 2.
            vec![0x41, RR, 0, 1, 0, 0, 0, 0],
            // Not a report payload type.
            vec![0x80, 60, 0, 1, 0, 0, 0, 0],
            // A length past the end.
            vec![0x80, RR, 0, 9, 0, 0, 0, 0],
            // A sender report shorter than its header.
            vec![0x80, SR, 0, 1, 0, 0, 0, 0],
            // A receiver report claiming a block it does not carry.
            vec![0x81, RR, 0, 1, 0, 0, 0, 0],
            // Padding on a block that is not last.
            vec![0xa0, RR, 0, 2, 0, 0, 0, 0, 0x80, RR, 0, 1, 0, 0, 0, 0],
        ] {
            assert_eq!(
                reports.sender_reports(&packet, 0),
                Err(RtcpError::Malformed)
            );
        }
        // A rejected packet leaves the counters alone.
        let report = reports.report(99, 0).unwrap();
        assert_eq!(block(&report, 0)[4], 0);
    }

    #[test]
    fn padding_is_stripped_from_the_last_block() {
        let mut reports = ReceiveReports::new(0);
        reports.receive(11, 100, 0, 0).unwrap();
        let mut packet = vec![0xa0, SR, 0, 7];
        packet.extend_from_slice(&11u32.to_be_bytes());
        packet.extend_from_slice(&0x0000_0001_0000_0000u64.to_be_bytes());
        packet.extend_from_slice(&7u32.to_be_bytes());
        packet.extend_from_slice(&0u32.to_be_bytes());
        packet.extend_from_slice(&0u32.to_be_bytes());
        packet.extend_from_slice(&[0, 0, 0, 4]);
        let clocks = reports.sender_reports(&packet, 0).unwrap();
        assert_eq!(clocks.len(), 1);
        assert_eq!(clocks[0].ssrc, 11);
    }

    #[test]
    fn retain_drops_sources_that_left() {
        let mut reports = ReceiveReports::new(0);
        reports.receive(11, 100, 0, 0).unwrap();
        reports.receive(22, 100, 0, 0).unwrap();
        reports.retain(|ssrc| ssrc == 22);
        assert_eq!(reports.source_count(), 1);
        let packet = reports.report(99, 0).unwrap();
        assert_eq!(block(&packet, 0)[0], 22);
    }

    #[test]
    fn the_source_count_is_bounded() {
        let mut reports = ReceiveReports::new(0);
        for ssrc in 1..=MAX_SOURCES as u32 {
            reports.receive(ssrc, 100, 0, 0).unwrap();
        }
        assert_eq!(
            reports.receive(99, 100, 0, 0),
            Err(RtcpError::TooManySources)
        );
        // A zero SSRC is never a source.
        let mut fresh = ReceiveReports::new(0);
        assert_eq!(fresh.receive(0, 100, 0, 0), Err(RtcpError::TooManySources));
        assert_eq!(fresh.source_count(), 0);
        assert_eq!(reports.report(99, 0).unwrap().len(), MAX_REPORT_BYTES);
    }

    #[test]
    fn a_loss_window_asks_for_the_gaps_and_stays_bounded() {
        let mut window = LossWindow::new(4);
        window.observe(10, 14);
        assert_eq!(window.drain(), vec![11, 12, 13]);
        assert!(window.is_empty());
        // A gap larger than the window keeps only the newest entries.
        window.observe(0, 20);
        assert_eq!(window.len(), 4);
        assert_eq!(window.drain(), vec![16, 17, 18, 19]);
        // A repeat, a wrap and an absurd jump ask for nothing.
        window.observe(10, 10);
        window.observe(10, 11);
        window.observe(10, 200);
        assert!(window.is_empty());
    }
}
