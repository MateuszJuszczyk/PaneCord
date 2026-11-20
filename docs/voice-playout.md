# Video playout

A frame that arrives is not a frame that should be shown. It has to wait until its
presentation time is close enough that decoding it now would not leave it sitting in a
decoder queue. `pc_voice::playout` owns that wait and the reset policy that keeps a broken
stream from replaying stale pictures.

Nothing here decodes, renders, or touches a device. The caller owns the clock, the decoder
and the sink.

## Mapping RTP time to local time

`RtpClock::anchor(ssrc, rtp, arrived, rate)` anchors one RTP timestamp to the local time it
arrived, and `presentation(timestamp)` maps any other timestamp through it. The difference
is taken as a signed 32-bit wrap, so a timestamp from before the anchor maps backwards and
a timestamp across the wrap maps forwards.

`from_report` builds the same anchor from a `rtcp::SenderReport` the caller has already
authenticated. The NTP field is deliberately not used: it is only meaningful for the
round-trip arithmetic a receiver report already does, and the local arrival time is the
anchor a playout queue needs. A zero clock rate is refused rather than divided by.

## Scheduling

`Playout` is a queue ordered by presentation time. `deadline()` is the front frame's
presentation time minus the decode lead, and `pop(now)` returns:

| Result | Meaning |
|---|---|
| `Waiting` | nothing is due yet |
| `Ready(frame)` | the front frame is due and was handed over |
| `Expired` | the front frame was too late, so the queue was cleared |

The lead defaults to 40 ms and is clamped to 8–100 ms. A lead of zero would decode nothing
in time; a lead of a second would defeat the point of scheduling.

A frame whose presentation time is more than `MAX_LATE_MS` (250 ms) behind is not decoded.
The queue is cleared instead, because the pictures behind it are older still and replaying
them would only add latency.

## Reset policy

Four conditions mean the timeline is no longer trustworthy, and each clears the queue:

- **rewind** — the frame is scheduled before the frame already queued behind it;
- **source change** — the frame is from a different SSRC than the one queued;
- **ahead** — the frame is scheduled more than `MAX_AHEAD_MS` (500 ms) in the future, which
  is a clock discontinuity rather than a frame;
- **expired** — the frame's presentation time is already more than `MAX_LATE_MS` behind.

After a reset only a keyframe is accepted, because a decoder that lost its reference
cannot start from a predicted picture. A frame refused for that reason is
`PlayoutRejection::NeedsKeyframe`.

The queue is also bounded at `MAX_FRAMES` (64) and `MAX_BYTES` (8 MiB). Hitting either
clears the queue and returns `PlayoutRejection::Full`, so a stalled consumer cannot grow
the queue without limit.

## Counters

`take_stats` returns what was measured, not estimated: late, resets, dropped, depth,
rewinds, source changes, expired, pressure and ahead. A caller can log them without
touching the queue.

## Integration

`PlayoutFrame::from_video(frame, codec, clock)` converts a reassembled `video::VideoFrame`
into a queued frame, taking the keyframe flag from `video_codec` and the presentation time
from the clock. The codec is supplied by the caller because the receiver does not know what
the call negotiated.

## Not covered

- No audio master clock. The lead is a fixed value, not a measurement of device latency, so
  audio and video are not synchronised against each other.
- No decoder and no renderer. A `Ready` frame is encoded bytes; nothing turns it into a
  picture.
- No sender report consumer loop. `from_report` exists, but nothing feeds it a report and
  nothing re-anchors when a new one arrives.
- No frame-rate adaptation, no pacing, no jitter estimate.
- Nothing is verified against a live Discord voice server or a real decoder. The fixtures
  are synthetic.
