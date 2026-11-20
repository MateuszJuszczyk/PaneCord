//! Bounded decode scheduling for received video. See docs/voice-playout.md.
//!
//! A frame that arrives is not a frame that should be shown: it has to wait until its
//! presentation time is close enough that decoding it now would not leave it sitting in a
//! decoder queue. This module owns that wait, and the reset policy that keeps a broken
//! stream from replaying stale pictures.
//!
//! Nothing here decodes, renders, or touches a device. The caller owns the clock, the
//! decoder and the sink.

use std::collections::VecDeque;

/// How many frames one playout queue holds before it gives up and waits for a keyframe.
pub const MAX_FRAMES: usize = 64;
/// How many encoded bytes one playout queue holds.
pub const MAX_BYTES: usize = 8 * 1024 * 1024;
/// How long before its presentation time a frame is handed to the decoder.
pub const DEFAULT_LEAD_MS: u64 = 40;
/// The shortest decode lead a caller may ask for.
pub const MIN_LEAD_MS: u64 = 8;
/// The longest decode lead a caller may ask for.
pub const MAX_LEAD_MS: u64 = 100;
/// A frame scheduled further ahead than this is a clock discontinuity, not a frame.
pub const MAX_AHEAD_MS: u64 = 500;
/// A frame whose presentation time is further behind than this is not worth decoding.
pub const MAX_LATE_MS: u64 = 250;

/// Maps RTP timestamps to the caller's clock.
///
/// A sender report anchors one RTP timestamp to the local time it arrived. The NTP field
/// is not used here: it is only meaningful for the round-trip arithmetic a receiver report
/// already does, and the local arrival time is the anchor a playout queue needs.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RtpClock {
    ssrc: u32,
    rtp: u32,
    at: u64,
    rate: u32,
}

impl RtpClock {
    /// Anchor `rtp` to the local time `arrived`. `rate` is the RTP clock rate — 90 kHz for
    /// video. A zero rate has no meaning, so it is refused rather than divided by.
    pub fn anchor(ssrc: u32, rtp: u32, arrived: u64, rate: u32) -> Option<Self> {
        (rate != 0).then_some(Self {
            ssrc,
            rtp,
            at: arrived,
            rate,
        })
    }

    /// Anchor from a sender report the caller has already authenticated.
    pub fn from_report(
        report: &crate::rtcp::SenderReport,
        arrived: u64,
        rate: u32,
    ) -> Option<Self> {
        Self::anchor(report.ssrc, report.rtp, arrived, rate)
    }

    pub fn ssrc(&self) -> u32 {
        self.ssrc
    }

    /// The local time `timestamp` should be shown, in milliseconds. The difference is
    /// taken as a signed wrap, so a timestamp from before the anchor maps backwards and a
    /// timestamp across the 32-bit wrap maps forwards.
    pub fn presentation(&self, timestamp: u32) -> u64 {
        let delta = i64::from(timestamp.wrapping_sub(self.rtp) as i32);
        let offset = delta.saturating_mul(1_000) / i64::from(self.rate);
        (self.at as i64).saturating_add(offset).max(0) as u64
    }
}

/// One frame waiting for its presentation time.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PlayoutFrame {
    pub ssrc: u32,
    pub timestamp: u32,
    pub data: Vec<u8>,
    /// Whether the frame can start a decoder. A queue that was reset needs one.
    pub keyframe: bool,
    /// The local time the frame should be shown, from [`RtpClock::presentation`].
    pub presentation: u64,
}

impl PlayoutFrame {
    /// Queue a reassembled frame at the time its RTP timestamp maps to. The codec is
    /// supplied by the caller because the receiver does not know what the call
    /// negotiated.
    pub fn from_video(
        frame: crate::video::VideoFrame,
        codec: crate::video_codec::VideoCodec,
        clock: &RtpClock,
    ) -> Self {
        Self {
            ssrc: frame.ssrc,
            timestamp: frame.timestamp,
            keyframe: codec.is_keyframe(&frame.data),
            presentation: clock.presentation(frame.timestamp),
            data: frame.data,
        }
    }
}

/// Why a frame was not queued.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PlayoutRejection {
    /// The queue was reset and the frame cannot start a decoder.
    NeedsKeyframe,
    /// The queue is at its frame or byte ceiling.
    Full,
}

/// What [`Playout::pop`] found.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum PlayoutPop {
    /// Nothing is due yet.
    Waiting,
    /// The front frame is due and was handed over.
    Ready(PlayoutFrame),
    /// The front frame was too late, so the queue was cleared.
    Expired,
}

/// Counters a caller can log. Nothing here is an estimate.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct PlayoutStats {
    /// Frames queued after their presentation time had already passed.
    pub late: u64,
    /// How many times the queue was cleared.
    pub resets: u64,
    /// How many queued frames were discarded by a reset.
    pub dropped: u64,
    /// The deepest the queue has been.
    pub depth: u64,
    /// Frames that arrived before the frame already queued behind them.
    pub rewinds: u64,
    /// Frames from a different SSRC than the one already queued.
    pub source_changes: u64,
    /// Frames whose presentation time was already too far behind.
    pub expired: u64,
    /// Frames refused because the queue was full.
    pub pressure: u64,
    /// Frames scheduled further ahead than [`MAX_AHEAD_MS`].
    pub ahead: u64,
}

/// A bounded queue of frames ordered by presentation time.
#[derive(Default)]
pub struct Playout {
    queue: VecDeque<PlayoutFrame>,
    bytes: usize,
    stats: PlayoutStats,
    lead: u64,
}

impl Playout {
    pub fn new() -> Self {
        Self::default()
    }

    /// How long before its presentation time a frame is handed over. Clamped, because a
    /// lead of zero would decode nothing in time and a lead of a second would defeat the
    /// point of scheduling.
    pub fn set_lead(&mut self, lead: u64) {
        self.lead = lead.clamp(MIN_LEAD_MS, MAX_LEAD_MS);
    }

    pub fn lead(&self) -> u64 {
        if self.lead == 0 {
            DEFAULT_LEAD_MS
        } else {
            self.lead
        }
    }

    pub fn len(&self) -> usize {
        self.queue.len()
    }

    pub fn is_empty(&self) -> bool {
        self.queue.is_empty()
    }

    pub fn bytes(&self) -> usize {
        self.bytes
    }

    /// Queue a frame. A frame that arrives out of order, from another source, too far
    /// ahead, or already too late means the timeline is no longer trustworthy, so the
    /// queue is cleared and only a keyframe is accepted afterwards.
    pub fn push(&mut self, frame: PlayoutFrame, now: u64) -> Result<(), PlayoutRejection> {
        let rewind = self
            .queue
            .back()
            .is_some_and(|queued| frame.presentation < queued.presentation);
        let source_change = self
            .queue
            .back()
            .is_some_and(|queued| queued.ssrc != frame.ssrc);
        let ahead = frame.presentation > now.saturating_add(MAX_AHEAD_MS);
        let expired = now.saturating_sub(frame.presentation) > MAX_LATE_MS;
        if rewind || source_change || ahead || expired {
            self.stats.rewinds += u64::from(rewind);
            self.stats.source_changes += u64::from(source_change);
            self.stats.ahead += u64::from(ahead);
            self.stats.expired += u64::from(expired);
            self.clear();
            if !frame.keyframe {
                return Err(PlayoutRejection::NeedsKeyframe);
            }
        }
        if self.queue.len() >= MAX_FRAMES || frame.data.len() > MAX_BYTES.saturating_sub(self.bytes)
        {
            self.stats.pressure += 1;
            self.clear();
            return Err(PlayoutRejection::Full);
        }
        self.stats.late += u64::from(frame.presentation < now);
        self.bytes += frame.data.len();
        self.queue.push_back(frame);
        self.stats.depth = self.stats.depth.max(self.queue.len() as u64);
        Ok(())
    }

    /// When the front frame should be handed to the decoder, or `None` when the queue is
    /// empty.
    pub fn deadline(&self) -> Option<u64> {
        self.queue
            .front()
            .map(|frame| frame.presentation.saturating_sub(self.lead()))
    }

    /// Hand over the front frame if it is due. A frame that is already too late is not
    /// decoded: the queue is cleared instead, because the pictures behind it are older
    /// still and replaying them would only add latency.
    pub fn pop(&mut self, now: u64) -> PlayoutPop {
        let Some(due) = self.deadline() else {
            return PlayoutPop::Waiting;
        };
        if now < due {
            return PlayoutPop::Waiting;
        }
        let Some(front) = self.queue.front() else {
            return PlayoutPop::Waiting;
        };
        if now.saturating_sub(front.presentation) > MAX_LATE_MS {
            self.stats.expired += 1;
            self.clear();
            return PlayoutPop::Expired;
        }
        let frame = self.queue.pop_front().expect("deadline has a frame");
        self.bytes -= frame.data.len();
        PlayoutPop::Ready(frame)
    }

    /// Discard everything queued. Returns whether anything was discarded.
    pub fn clear(&mut self) -> bool {
        let discarded = !self.queue.is_empty();
        self.stats.resets += u64::from(discarded);
        self.stats.dropped += self.queue.len() as u64;
        self.queue.clear();
        self.bytes = 0;
        discarded
    }

    /// Take the counters accumulated since the last call.
    pub fn take_stats(&mut self) -> PlayoutStats {
        std::mem::take(&mut self.stats)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn frame(presentation: u64, keyframe: bool) -> PlayoutFrame {
        PlayoutFrame {
            ssrc: 1,
            timestamp: presentation as u32,
            data: vec![0; 8],
            keyframe,
            presentation,
        }
    }

    #[test]
    fn a_sender_report_anchors_rtp_time_to_local_time() {
        let clock = RtpClock::anchor(1, 90_000, 1_000, 90_000).unwrap();
        assert_eq!(clock.ssrc(), 1);
        assert_eq!(clock.presentation(90_000), 1_000);
        assert_eq!(clock.presentation(99_000), 1_100);
        // A timestamp from before the anchor maps backwards.
        assert_eq!(clock.presentation(81_000), 900);
        // A zero clock rate has no meaning.
        assert!(RtpClock::anchor(1, 0, 0, 0).is_none());
    }

    #[test]
    fn the_rtp_wrap_is_a_signed_difference() {
        let clock = RtpClock::anchor(1, 0xffff_ff00, 1_000, 90_000).unwrap();
        // 512 ticks past the wrap, which is 5 ms at 90 kHz.
        assert_eq!(clock.presentation(0x0000_0100), 1_005);
        // And 512 ticks before it.
        assert_eq!(clock.presentation(0xffff_fd00), 995);
    }

    #[test]
    fn a_frame_is_handed_over_one_lead_before_its_presentation_time() {
        let mut playout = Playout::new();
        assert_eq!(playout.lead(), DEFAULT_LEAD_MS);
        playout.push(frame(1_000, true), 900).unwrap();
        assert_eq!(playout.deadline(), Some(960));
        assert_eq!(playout.pop(959), PlayoutPop::Waiting);
        assert_eq!(playout.pop(960), PlayoutPop::Ready(frame(1_000, true)));
        assert!(playout.is_empty());
        assert_eq!(playout.bytes(), 0);
        assert_eq!(playout.pop(1_000), PlayoutPop::Waiting);
    }

    #[test]
    fn the_lead_is_clamped_to_a_useful_range() {
        let mut playout = Playout::new();
        playout.set_lead(0);
        assert_eq!(playout.lead(), MIN_LEAD_MS);
        playout.set_lead(5_000);
        assert_eq!(playout.lead(), MAX_LEAD_MS);
        playout.set_lead(50);
        assert_eq!(playout.lead(), 50);
    }

    #[test]
    fn a_frame_that_is_too_late_clears_the_queue_instead_of_being_decoded() {
        let mut playout = Playout::new();
        playout.push(frame(1_000, true), 900).unwrap();
        playout.push(frame(1_040, true), 900).unwrap();
        assert_eq!(playout.pop(1_000 + MAX_LATE_MS + 1), PlayoutPop::Expired);
        assert!(playout.is_empty());
        let stats = playout.take_stats();
        assert_eq!(stats.expired, 1);
        assert_eq!(stats.dropped, 2);
        assert_eq!(stats.resets, 1);
    }

    #[test]
    fn a_rewind_clears_the_queue_and_demands_a_keyframe() {
        let mut playout = Playout::new();
        playout.push(frame(1_000, true), 900).unwrap();
        assert_eq!(
            playout.push(frame(900, false), 900),
            Err(PlayoutRejection::NeedsKeyframe)
        );
        assert!(playout.is_empty());
        // The keyframe that follows is accepted, because the queue is now empty.
        playout.push(frame(1_100, true), 900).unwrap();
        assert_eq!(playout.len(), 1);
        let stats = playout.take_stats();
        assert_eq!(stats.rewinds, 1);
        assert_eq!(stats.dropped, 1);
    }

    #[test]
    fn a_source_change_clears_the_queue_and_demands_a_keyframe() {
        let mut playout = Playout::new();
        playout.push(frame(1_000, true), 900).unwrap();
        let mut other = frame(1_040, false);
        other.ssrc = 2;
        assert_eq!(
            playout.push(other, 900),
            Err(PlayoutRejection::NeedsKeyframe)
        );
        assert_eq!(playout.take_stats().source_changes, 1);
    }

    #[test]
    fn a_frame_scheduled_too_far_ahead_is_a_clock_discontinuity() {
        let mut playout = Playout::new();
        playout.push(frame(1_000, true), 900).unwrap();
        let far = 900 + MAX_AHEAD_MS + 1;
        assert_eq!(
            playout.push(frame(far, false), 900),
            Err(PlayoutRejection::NeedsKeyframe)
        );
        assert_eq!(playout.take_stats().ahead, 1);
        // Exactly at the ceiling is still a frame, not a discontinuity.
        let mut playout = Playout::new();
        playout.push(frame(900 + MAX_AHEAD_MS, true), 900).unwrap();
        assert_eq!(playout.len(), 1);
    }

    #[test]
    fn the_queue_is_bounded_by_frames_and_by_bytes() {
        let mut playout = Playout::new();
        for index in 0..MAX_FRAMES as u64 {
            playout.push(frame(1_000 + index, true), 900).unwrap();
        }
        assert_eq!(playout.len(), MAX_FRAMES);
        assert_eq!(
            playout.push(frame(1_000 + MAX_FRAMES as u64, true), 900),
            Err(PlayoutRejection::Full)
        );
        assert!(playout.is_empty());
        assert_eq!(playout.take_stats().pressure, 1);

        let mut playout = Playout::new();
        let mut huge = frame(1_000, true);
        huge.data = vec![0; MAX_BYTES + 1];
        assert_eq!(playout.push(huge, 900), Err(PlayoutRejection::Full));
        assert_eq!(playout.bytes(), 0);
    }

    #[test]
    fn a_frame_queued_after_its_presentation_time_is_counted_as_late() {
        let mut playout = Playout::new();
        playout.push(frame(1_000, true), 1_010).unwrap();
        assert_eq!(playout.take_stats().late, 1);
        // It is still handed over, because it is not past the late ceiling yet.
        assert_eq!(playout.pop(1_010), PlayoutPop::Ready(frame(1_000, true)));
    }

    #[test]
    fn a_reassembled_frame_is_queued_at_its_presentation_time() {
        use crate::video_codec::VideoCodec;
        let clock = RtpClock::anchor(1, 90_000, 1_000, 90_000).unwrap();
        let mut data = vec![0, 0, 0, 1];
        data.extend_from_slice(&[0x65, 0x88]);
        let frame = crate::video::VideoFrame {
            ssrc: 1,
            timestamp: 99_000,
            data,
        };
        let queued = PlayoutFrame::from_video(frame, VideoCodec::H264, &clock);
        assert_eq!(queued.presentation, 1_100);
        assert_eq!(queued.timestamp, 99_000);
        assert!(queued.keyframe);
        assert_eq!(queued.data.len(), 6);
    }

    #[test]
    fn clearing_an_empty_queue_is_not_a_reset() {
        let mut playout = Playout::new();
        assert!(!playout.clear());
        assert_eq!(playout.take_stats().resets, 0);
        playout.push(frame(1_000, true), 900).unwrap();
        assert!(playout.clear());
        assert_eq!(playout.take_stats().resets, 1);
    }
}
