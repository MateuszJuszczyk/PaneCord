//! RFC 4585 Generic NACK (RTPFB, FMT 1). See docs/voice-nack.md.
//!
//! A receiver that notices a hole in the video sequence can ask for it back. This module
//! owns the retry policy and the wire encoding; it does not own the socket, the clock or
//! the encryption. Nothing here advertises bandwidth: a request names only the packets
//! that were observed missing.

use std::collections::BTreeMap;

/// How many sequence numbers one request can name. The bitmask covers 16 neighbours per
/// entry, so 64 entries describe a burst of up to 1024 packets.
pub const MAX_REQUESTS: usize = 64;
/// How many holes one receiver tracks before the oldest is forgotten.
pub const MAX_HOLES: usize = 256;
/// How many times one hole is asked for before it is given up on.
pub const MAX_ATTEMPTS: u8 = 3;
/// The largest request this module can produce: 8 header bytes, the media SSRC, and four
/// bytes per entry.
pub const MAX_REPORT_BYTES: usize = 8 + 4 + MAX_REQUESTS * 4;

/// A hole is not asked for before this, because it may still be reordering.
pub const REORDER_GRACE_MS: u64 = 20;
/// A hole is not asked for after this, because the frame it belongs to is already stale.
pub const REPAIR_AGE_MS: u64 = 200;
/// The minimum gap between two requests for the same hole.
pub const RETRY_MS: u64 = 20;
/// The minimum gap between two request packets.
pub const FEEDBACK_INTERVAL_MS: u64 = 20;

/// RTPFB: generic RTP feedback.
const RTPFB: u8 = 205;
/// The generic NACK format of RTPFB.
const FMT_NACK: u8 = 1;

/// One request packet, ready to be encrypted and sent.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NackReport {
    /// The 8-byte RTPFB header: version, format, length and the sender's own SSRC.
    pub header: [u8; 8],
    /// The media SSRC followed by the picture-id and bitmask entries.
    pub body: Vec<u8>,
    /// How many sequence numbers the request names.
    pub requested: usize,
}

impl NackReport {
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

struct Hole {
    /// When the hole was first noticed.
    since: u64,
    /// When it was first asked for, if it ever was.
    first_sent: Option<u64>,
    /// When it was last asked for, if it ever was.
    last_sent: Option<u64>,
    attempts: u8,
}

/// The holes one receiver is waiting on, and how often it has asked for each.
#[derive(Default)]
pub struct NackRequests {
    holes: BTreeMap<u16, Hole>,
    next_feedback: Option<u64>,
}

impl NackRequests {
    pub fn new() -> Self {
        Self::default()
    }

    /// How many holes are still being tracked.
    pub fn pending(&self) -> usize {
        self.holes.len()
    }

    /// Record that `sequence` did not arrive. A hole that is already known keeps its
    /// original age, so a repeated observation cannot postpone the first request.
    pub fn observe(&mut self, sequence: u16, now: u64) {
        if self.holes.contains_key(&sequence) {
            return;
        }
        if self.holes.len() >= MAX_HOLES
            && let Some(oldest) = self
                .holes
                .iter()
                .min_by_key(|(_, hole)| hole.since)
                .map(|(sequence, _)| *sequence)
        {
            self.holes.remove(&oldest);
        }
        self.holes.insert(
            sequence,
            Hole {
                since: now,
                first_sent: None,
                last_sent: None,
                attempts: 0,
            },
        );
    }

    /// Record that `sequence` arrived after all, so it is no longer a hole.
    pub fn fill(&mut self, sequence: u16) {
        self.holes.remove(&sequence);
    }

    /// Forget the holes the caller no longer cares about, for instance after a new
    /// sequence epoch.
    pub fn retain(&mut self, mut keep: impl FnMut(u16) -> bool) {
        self.holes.retain(|sequence, _| keep(*sequence));
    }

    fn due(hole: &Hole, now: u64) -> bool {
        let age = now.saturating_sub(hole.since);
        (REORDER_GRACE_MS..REPAIR_AGE_MS).contains(&age)
            && hole.attempts < MAX_ATTEMPTS
            && hole
                .last_sent
                .is_none_or(|at| now.saturating_sub(at) >= RETRY_MS)
    }

    /// Build the next request, or `None` when nothing is due. Holes that are too old are
    /// dropped first, so the map cannot grow without bound.
    pub fn nack(&mut self, sender: u32, media: u32, now: u64) -> Option<NackReport> {
        self.holes
            .retain(|_, hole| now.saturating_sub(hole.since) < REPAIR_AGE_MS);
        if self.next_feedback.is_some_and(|at| now < at) {
            return None;
        }
        // Holes that were never asked for go first, so a burst larger than one packet
        // cannot starve the tail behind holes that are already being retried.
        let mut requests: Vec<u16> = Vec::with_capacity(MAX_REQUESTS);
        for (&sequence, hole) in &self.holes {
            if hole.attempts == 0 && Self::due(hole, now) {
                requests.push(sequence);
                if requests.len() == MAX_REQUESTS {
                    break;
                }
            }
        }
        if requests.len() < MAX_REQUESTS {
            for (&sequence, hole) in &self.holes {
                if hole.attempts > 0 && Self::due(hole, now) {
                    requests.push(sequence);
                    if requests.len() == MAX_REQUESTS {
                        break;
                    }
                }
            }
        }
        if requests.is_empty() {
            return None;
        }
        requests.sort_unstable();
        for sequence in &requests {
            if let Some(hole) = self.holes.get_mut(sequence) {
                hole.first_sent.get_or_insert(now);
                hole.last_sent = Some(now);
                hole.attempts += 1;
            }
        }
        self.next_feedback = Some(now.saturating_add(FEEDBACK_INTERVAL_MS));
        let mut body = Vec::with_capacity(4 + requests.len() * 4);
        body.extend_from_slice(&media.to_be_bytes());
        let mut at = 0;
        while at < requests.len() {
            let picture = requests[at];
            at += 1;
            let mut mask = 0u16;
            while at < requests.len() {
                let distance = requests[at].wrapping_sub(picture);
                if distance > 16 {
                    break;
                }
                mask |= 1 << (distance - 1);
                at += 1;
            }
            body.extend_from_slice(&picture.to_be_bytes());
            body.extend_from_slice(&mask.to_be_bytes());
        }
        let mut header = [0x80 | FMT_NACK, RTPFB, 0, 0, 0, 0, 0, 0];
        header[2..4].copy_from_slice(&((body.len() / 4 + 1) as u16).to_be_bytes());
        header[4..].copy_from_slice(&sender.to_be_bytes());
        Some(NackReport {
            header,
            body,
            requested: requests.len(),
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_hole_is_not_asked_for_before_the_reorder_grace() {
        let mut requests = NackRequests::new();
        for sequence in [100, 101, 103] {
            requests.observe(sequence, 0);
        }
        assert!(requests.nack(7, 9, 19).is_none());
        let report = requests.nack(7, 9, 20).unwrap();
        assert_eq!(report.header, [0x81, 205, 0, 3, 0, 0, 0, 7]);
        // Media SSRC, then picture id 100 with bits 0 and 2 set: 101 and 103.
        assert_eq!(report.body, [0, 0, 0, 9, 0, 100, 0, 5]);
        assert_eq!(report.requested, 3);
        assert_eq!(report.packet().len(), 16);
        // The holes stay tracked: a request is not a resolution.
        assert_eq!(requests.pending(), 3);
    }

    #[test]
    fn a_retry_waits_for_the_retry_interval_and_stops_after_three_attempts() {
        let mut requests = NackRequests::new();
        requests.observe(100, 0);
        assert!(requests.nack(7, 9, 20).is_some());
        // The packet interval has passed, but the per-hole retry interval has not.
        assert!(requests.nack(7, 9, 39).is_none());
        assert!(requests.nack(7, 9, 40).is_some());
        assert!(requests.nack(7, 9, 60).is_some());
        // Three attempts is the ceiling, and the hole is still young enough to matter.
        assert!(requests.nack(7, 9, 80).is_none());
        assert_eq!(requests.pending(), 1);
    }

    #[test]
    fn a_hole_older_than_the_repair_age_is_dropped_without_a_request() {
        let mut requests = NackRequests::new();
        requests.observe(100, 0);
        assert!(requests.nack(7, 9, REPAIR_AGE_MS).is_none());
        assert_eq!(requests.pending(), 0);
    }

    #[test]
    fn a_filled_hole_is_never_asked_for() {
        let mut requests = NackRequests::new();
        requests.observe(100, 0);
        requests.observe(101, 0);
        requests.fill(100);
        let report = requests.nack(7, 9, 20).unwrap();
        assert_eq!(report.body, [0, 0, 0, 9, 0, 101, 0, 0]);
        assert_eq!(report.requested, 1);
        // Filling a hole that was never observed is not an error.
        requests.fill(999);
        assert_eq!(requests.pending(), 1);
    }

    #[test]
    fn the_bitmask_covers_sixteen_neighbours_and_then_starts_a_new_entry() {
        let mut requests = NackRequests::new();
        requests.observe(100, 0);
        requests.observe(116, 0);
        let report = requests.nack(7, 9, 20).unwrap();
        assert_eq!(report.body, [0, 0, 0, 9, 0, 100, 0x80, 0x00]);
        let mut requests = NackRequests::new();
        requests.observe(100, 0);
        requests.observe(117, 0);
        let report = requests.nack(7, 9, 20).unwrap();
        assert_eq!(report.body, [0, 0, 0, 9, 0, 100, 0, 0, 0, 117, 0, 0]);
        assert_eq!(report.requested, 2);
    }

    #[test]
    fn a_burst_larger_than_one_packet_does_not_starve_the_tail() {
        let mut requests = NackRequests::new();
        for sequence in 0..100u16 {
            requests.observe(sequence, 0);
        }
        let first = requests.nack(7, 9, 20).unwrap();
        assert_eq!(first.requested, MAX_REQUESTS);
        assert_eq!(&first.body[4..6], &[0, 0]);
        // The first 64 are now being retried; the remaining 36 have never been asked for,
        // so they are selected first and the retries only fill what is left.
        let second = requests.nack(7, 9, 40).unwrap();
        assert_eq!(second.requested, MAX_REQUESTS);
        // After two packets no hole is still waiting for its first request.
        assert!(requests.holes.values().all(|hole| hole.attempts > 0));
        assert_eq!(requests.pending(), 100);
    }

    #[test]
    fn the_hole_map_is_bounded() {
        let mut requests = NackRequests::new();
        for sequence in 0..(MAX_HOLES as u16 + 10) {
            requests.observe(sequence, u64::from(sequence));
        }
        assert_eq!(requests.pending(), MAX_HOLES);
        // The oldest were forgotten, so the newest are still tracked.
        assert!(requests.holes.contains_key(&(MAX_HOLES as u16 + 9)));
        assert!(!requests.holes.contains_key(&0));
    }

    #[test]
    fn a_request_never_exceeds_the_voice_mtu() {
        let mut requests = NackRequests::new();
        // Spaced further apart than the bitmask reaches, so every hole costs its own entry.
        for sequence in 0..MAX_REQUESTS as u16 {
            requests.observe(sequence.wrapping_mul(17), 0);
        }
        let report = requests.nack(7, 9, 20).unwrap();
        assert_eq!(report.requested, MAX_REQUESTS);
        assert_eq!(report.len(), MAX_REPORT_BYTES);
        assert!(report.len() <= 1_200);
        assert!(report.body.len().is_multiple_of(4));
    }
}
