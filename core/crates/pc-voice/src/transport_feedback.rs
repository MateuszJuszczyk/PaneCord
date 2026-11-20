//! Transport-wide arrival feedback (RTPFB, FMT 15). See docs/voice-transport-feedback.md.
//!
//! The receiver reports which transport sequence numbers arrived and when, so the sender
//! can tell a congested link from a lossy one. Nothing here estimates bandwidth: the
//! report advertises only authenticated arrivals and the arrival times it measured. The
//! caller owns the socket, the send cadence and the encryption.

use std::collections::VecDeque;

/// How many sequence numbers one feedback state can describe. A voice call never needs
/// more, and the bound is what keeps a stalled stream from growing without limit.
pub const HISTORY: usize = 2_048;
/// How many packets one report describes. The status vector is run-length encoded, so a
/// larger report would not be smaller per packet.
pub const MAX_REPORT_PACKETS: usize = 256;
/// The largest report this module can produce: 8 header bytes, 12 body bytes, at most two
/// status bytes and two delta bytes per packet, and up to three padding bytes.
pub const MAX_REPORT_BYTES: usize = 8 + 12 + MAX_REPORT_PACKETS * 4 + 3;

/// RTPFB: generic RTP feedback.
const RTPFB: u8 = 205;
/// The transport-wide congestion control format of RTPFB.
const FMT_TRANSPORT: u8 = 15;
/// Arrivals older than this are dropped rather than reported: one second, in 250 us ticks.
const AGE_TICKS: i64 = 4_000;
/// The caller's clock is in milliseconds; a tick is 250 us.
const TICKS_PER_MS: u64 = 4;
/// The reference time field is in 64 ms units, so one unit is 256 ticks.
const REFERENCE_TICKS: i64 = 256;
/// A status run is 13 bits, so this many packets share one word.
const MAX_RUN: usize = 8_192;

/// One transport-wide feedback packet, ready to be encrypted and sent.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TransportReport {
    /// The 8-byte RTPFB header: version, format, length and the sender's own SSRC.
    pub header: [u8; 8],
    /// The feedback body, already padded to a 32-bit boundary.
    pub body: Vec<u8>,
    /// How many of the described packets arrived.
    pub received: u64,
    /// How many of the described packets did not.
    pub missing: u64,
}

impl TransportReport {
    /// The header and body as one datagram.
    pub fn packet(&self) -> Vec<u8> {
        let mut packet = Vec::with_capacity(self.header.len() + self.body.len());
        packet.extend_from_slice(&self.header);
        packet.extend_from_slice(&self.body);
        packet
    }

    pub fn len(&self) -> usize {
        self.header.len() + self.body.len()
    }

    pub fn is_empty(&self) -> bool {
        false
    }
}

/// Arrival bookkeeping for one transport. Sequence numbers are the transport-wide counter
/// carried in the RTP header extension, not the per-stream RTP sequence.
pub struct TransportFeedback {
    started: u64,
    base: Option<u16>,
    arrivals: VecDeque<Option<i64>>,
    count: u8,
    discarded: u64,
    last: Option<i64>,
}

impl TransportFeedback {
    /// `now` is the caller's monotonic clock in milliseconds; every later call must use
    /// the same clock.
    pub fn new(now: u64) -> Self {
        Self {
            started: now,
            base: None,
            arrivals: VecDeque::new(),
            count: 0,
            discarded: 0,
            last: None,
        }
    }

    fn ticks(&self, now: u64) -> i64 {
        now.saturating_sub(self.started)
            .saturating_mul(TICKS_PER_MS)
            .min(i64::MAX as u64) as i64
    }

    /// How many sequence numbers are waiting to be described.
    pub fn pending(&self) -> usize {
        self.arrivals.len()
    }

    /// Count one authenticated arrival. A duplicate is ignored: the first arrival is the
    /// one that describes the network, and a retransmission says nothing new about it.
    pub fn receive(&mut self, sequence: u16, now: u64) {
        let at = self.ticks(now);
        // A gap longer than the age bound means the transport went quiet. The old epoch
        // cannot be described any more, so it is dropped rather than reported as loss.
        if self
            .last
            .is_some_and(|last| at.saturating_sub(last) > AGE_TICKS)
        {
            self.discarded += self.arrivals.len() as u64;
            self.arrivals.clear();
            self.base = None;
        }
        let base = *self.base.get_or_insert(sequence);
        let mut offset = i32::from(sequence.wrapping_sub(base) as i16);
        if offset < 0 {
            // Already described, or outside the bounded sequence epoch.
            return;
        }
        if offset as usize >= HISTORY {
            self.discarded += self.arrivals.len() as u64;
            self.arrivals.clear();
            self.base = Some(sequence);
            offset = 0;
        }
        self.arrivals
            .resize(self.arrivals.len().max(offset as usize + 1), None);
        if self.arrivals[offset as usize].is_none() {
            self.arrivals[offset as usize] = Some(at);
            self.last = Some(at);
        }
    }

    fn advance(&mut self, count: usize) {
        self.arrivals.drain(..count);
        self.base = self.base.map(|base| base.wrapping_add(count as u16));
    }

    /// How many arrivals were dropped without being described, since the last call.
    pub fn take_discarded(&mut self) -> u64 {
        std::mem::take(&mut self.discarded)
    }

    /// Build the next report, or `None` when there is nothing to describe. Arrivals that
    /// are too old to be useful are dropped first, so a report never describes a packet
    /// the sender could no longer act on.
    pub fn report(&mut self, sender: u32, now: u64) -> Option<TransportReport> {
        let oldest = self.ticks(now).saturating_sub(AGE_TICKS);
        while let Some(index) = self.arrivals.iter().position(Option::is_some) {
            if self.arrivals[index]? >= oldest {
                break;
            }
            self.discarded += (index + 1) as u64;
            self.advance(index + 1);
        }
        let anchor = self.arrivals.iter().flatten().next().copied()?;
        // The reference time is the anchor rounded down to a 64 ms unit, so every delta
        // is measured from a value the receiver can reconstruct.
        let reference = anchor / REFERENCE_TICKS;
        let mut previous = reference * REFERENCE_TICKS;
        let limit = self.arrivals.len().min(MAX_REPORT_PACKETS);
        let mut symbols = Vec::with_capacity(limit);
        let mut deltas = Vec::with_capacity(limit * 2);
        let mut received = 0u64;
        for arrival in self.arrivals.iter().take(limit) {
            let Some(at) = arrival else {
                symbols.push(0);
                continue;
            };
            let Ok(delta) = i16::try_from(at - previous) else {
                // A delta this large cannot be encoded. The report stops here and the
                // rest waits for the next one, rather than being described wrongly.
                break;
            };
            if let Ok(small) = u8::try_from(delta) {
                symbols.push(1);
                deltas.push(small);
            } else {
                symbols.push(2);
                deltas.extend_from_slice(&delta.to_be_bytes());
            }
            previous = *at;
            received += 1;
        }
        let count = symbols.len();
        let base = self.base?;
        let mut body = Vec::with_capacity(12 + count * 4);
        // Transport-wide feedback describes the transport, not one media stream.
        body.extend_from_slice(&[0; 4]);
        body.extend_from_slice(&base.to_be_bytes());
        body.extend_from_slice(&(count as u16).to_be_bytes());
        let reference = (reference as u32).to_be_bytes();
        body.extend_from_slice(&reference[1..]);
        body.push(self.count);
        body.extend_from_slice(&encode_status(&symbols));
        body.extend_from_slice(&deltas);
        while !body.len().is_multiple_of(4) {
            body.push(0);
        }
        let mut header = [0x80 | FMT_TRANSPORT, RTPFB, 0, 0, 0, 0, 0, 0];
        header[2..4].copy_from_slice(&((body.len() / 4 + 1) as u16).to_be_bytes());
        header[4..].copy_from_slice(&sender.to_be_bytes());
        self.advance(count);
        self.count = self.count.wrapping_add(1);
        Some(TransportReport {
            header,
            body,
            received,
            missing: count as u64 - received,
        })
    }
}

/// Run-length encode the status vector. Each word carries a two-bit status in bits 13..12
/// and the run length minus one in bits 11..0, with the run-length flag clear. A run never
/// exceeds [`MAX_REPORT_PACKETS`], so one word always describes it.
fn encode_status(symbols: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(symbols.len() * 2);
    let mut index = 0;
    while index < symbols.len() {
        let symbol = symbols[index];
        let mut run = 1;
        while index + run < symbols.len() && symbols[index + run] == symbol && run < MAX_RUN {
            run += 1;
        }
        let word = (u16::from(symbol) << 12) | (run as u16 - 1);
        out.extend_from_slice(&word.to_be_bytes());
        index += run;
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wire_feedback_preserves_wrap_reordering_loss_and_signed_arrival_deltas() {
        let mut feedback = TransportFeedback::new(0);
        for (sequence, ms) in [(65_534, 10), (0, 11), (65_535, 12), (65_535, 13), (1, 82)] {
            feedback.receive(sequence, ms);
        }
        let report = feedback.report(9, 100).unwrap();
        assert_eq!(report.header, [0x8f, 205, 0, 7, 0, 0, 0, 9]);
        assert_eq!(
            report.body,
            [
                0, 0, 0, 0, // transport-wide: no media SSRC
                255, 254, // base sequence 65534
                0, 4, // four packets described
                0, 0, 0, // reference time
                0, // feedback packet count
                0x10, 0x01, // status 1, run of two
                0x20, 0x01, // status 2, run of two
                40, 8, 255, 252, 1, 28, // deltas: +40, +8, -4, +284
                0, 0, // padding to a 32-bit boundary
            ]
        );
        assert_eq!((report.received, report.missing), (4, 0));
        assert_eq!(report.packet().len(), 32);
        // The duplicate at 13 ms was ignored, so the epoch advanced by four, not five.
        assert_eq!(feedback.pending(), 0);
        // 65535 is now behind the base, so it is not described again.
        feedback.receive(65_535, 101);
        assert!(feedback.report(9, 102).is_none());
        feedback.receive(3, 110);
        let report = feedback.report(9, 120).unwrap();
        assert_eq!(
            report.body,
            [
                0, 0, 0, 0, // transport-wide: no media SSRC
                0, 2, // base sequence 2
                0, 2, // two packets described
                0, 0, 1, // reference time 64 ms
                1, // second feedback packet
                0, 0, // status 0, run of one
                0x10, 0x00, // status 1, run of one
                184,  // delta from the 64 ms reference
                0, 0, 0, // padding
            ]
        );
        assert_eq!((report.received, report.missing), (1, 1));
    }

    #[test]
    fn history_feedback_datagrams_and_expired_arrivals_are_bounded() {
        let mut feedback = TransportFeedback::new(0);
        for sequence in 0..HISTORY as u16 {
            feedback.receive(sequence, 0);
        }
        assert_eq!(feedback.pending(), HISTORY);
        let mut received = 0;
        let mut reports = 0;
        while let Some(report) = feedback.report(9, 0) {
            assert!(report.len() <= MAX_REPORT_BYTES);
            assert!(report.len() <= 1_200);
            assert!(report.body.len().is_multiple_of(4));
            received += report.received;
            reports += 1;
        }
        assert_eq!(received, HISTORY as u64);
        assert_eq!(reports, HISTORY / MAX_REPORT_PACKETS);
        // A quiet transport drops its epoch instead of reporting it as loss.
        feedback.receive(HISTORY as u16, 1_001);
        assert!(feedback.report(9, 3_000).is_none());
        assert_eq!(feedback.take_discarded(), 1);
        feedback.receive(2_050, 3_000);
        feedback.receive(10_000, 3_000);
        let report = feedback.report(9, 3_000).unwrap();
        assert_eq!((report.received, report.missing), (1, 0));
        assert!(feedback.take_discarded() > 0);
        // A restarted transport sequence after inactivity must not be mistaken for
        // permanently stale packets from the previous sequence epoch.
        feedback.receive(1, 5_000);
        let report = feedback.report(9, 5_000).unwrap();
        assert_eq!((report.received, report.missing), (1, 0));
    }

    #[test]
    fn a_long_run_of_arrivals_costs_one_status_word() {
        let mut feedback = TransportFeedback::new(0);
        for sequence in 0..MAX_REPORT_PACKETS as u16 {
            feedback.receive(sequence, 0);
        }
        let report = feedback.report(9, 0).unwrap();
        // One run of 256 packets, then 256 zero deltas.
        assert_eq!(&report.body[12..14], &[0x10, 0xff]);
        assert_eq!(report.body.len(), 12 + 2 + MAX_REPORT_PACKETS + 2);
        assert_eq!((report.received, report.missing), (256, 0));
        assert!(report.body[14..].iter().all(|byte| *byte == 0));
    }

    #[test]
    fn a_report_of_nothing_but_loss_encodes_one_zero_run() {
        let mut feedback = TransportFeedback::new(0);
        feedback.receive(0, 0);
        feedback.receive(3, 0);
        let report = feedback.report(9, 0).unwrap();
        // Status 1 for the first packet, then a run of two zeroes.
        assert_eq!(&report.body[12..16], &[0x10, 0x00, 0x00, 0x01]);
        assert_eq!((report.received, report.missing), (2, 2));
        assert_eq!(report.body.len(), 12 + 4 + 2 + 2);
    }

    #[test]
    fn an_empty_state_produces_no_report() {
        let mut feedback = TransportFeedback::new(0);
        assert!(feedback.report(9, 0).is_none());
        assert_eq!(feedback.pending(), 0);
        assert_eq!(feedback.take_discarded(), 0);
    }

    #[test]
    fn the_feedback_count_wraps_rather_than_stalling() {
        let mut feedback = TransportFeedback::new(0);
        for round in 0..=u8::MAX {
            feedback.receive(round as u16, 0);
            let report = feedback.report(9, 0).unwrap();
            assert_eq!(report.body[11], round);
        }
        feedback.receive(256, 0);
        let report = feedback.report(9, 0).unwrap();
        assert_eq!(report.body[11], 0);
    }
}
