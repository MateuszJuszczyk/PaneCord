# Generic NACK

A receiver that notices a hole in the video sequence can ask for it back.
`pc_voice::nack` owns the retry policy and the wire encoding; it does not own the socket,
the clock or the encryption. Nothing here advertises bandwidth: a request names only the
packets that were observed missing.

`pc_voice::rtcp::LossWindow` is the raw gap detector — a bounded queue of the sequence
numbers a receiver is missing. `NackRequests` is the policy on top of it: how long to wait
before asking, how often to ask again, and when to give up.

## Policy

| Constant | Value | Meaning |
|---|---|---|
| `REORDER_GRACE_MS` | 20 | a hole is not asked for before this, because it may still be reordering |
| `REPAIR_AGE_MS` | 200 | a hole is not asked for after this, because its frame is already stale |
| `RETRY_MS` | 20 | the minimum gap between two requests for the same hole |
| `FEEDBACK_INTERVAL_MS` | 20 | the minimum gap between two request packets |
| `MAX_ATTEMPTS` | 3 | how many times one hole is asked for |
| `MAX_REQUESTS` | 64 | how many sequence numbers one packet names |
| `MAX_HOLES` | 256 | how many holes one receiver tracks |

A hole that is filled is removed, so a late arrival stops the retries. A hole that is
never filled is dropped once it passes `REPAIR_AGE_MS`, which is what keeps the map
bounded without a separate sweep.

`observe` on a hole that is already known keeps its original age, so a repeated
observation cannot postpone the first request.

## Fairness

Holes that have never been asked for are selected before holes that are being retried, and
the retries only fill what is left of the packet. Without that, a burst larger than one
packet would keep re-asking the same first 64 holes and the tail would never be requested
at all. The selected numbers are then sorted ascending before encoding, because the bitmask
assumes ascending order.

## Wire shape

`nack(sender, media, now)` returns one RTPFB packet — `0x81`, payload type 205, length in
32-bit words, the sender's own SSRC — or `None` when nothing is due.

The body is the media SSRC followed by picture-id and bitmask pairs. Bit *i* of the mask
means `picture + i + 1` is also missing, so one entry covers 17 consecutive numbers. A
distance greater than 16 starts a new entry.

`MAX_REPORT_BYTES` is 268 — 8 header bytes, the media SSRC, and four bytes per entry — so a
full request fits one datagram well under the 1200-byte voice MTU.

## Not covered

- No retransmission stream (RTX). A request asks the sender to resend on the media SSRC;
  nothing here receives a repair.
- No picture loss indication (PLI) and no full intra request (FIR). Those are separate
  RTPFB formats.
- No encryption. The caller seals the packet with the same transport key as the media.
- Nothing sends a request and nothing consumes one. The socket and the cadence belong to
  the caller.
- Nothing is verified against a live Discord voice server. The fixtures are hand-computed
  from the wire format, not captured from a session.
