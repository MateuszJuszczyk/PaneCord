# RTCP reception reports

The video path had no feedback channel: a receiver could tell that packets were missing
but had no way to say so. `pc_voice::rtcp` adds the bounded RFC 3550 receiver report and
the sender-clock reader, both offline and both driven by the caller's own clock.

## What it measures

`ReceiveReports` keeps one counter set per watched SSRC:

- **sequence accounting** follows RFC 3550 Appendix A.1 — wrap and reordering are
  accepted, a jump past 3000 is ignored once and only restarts the epoch when the packet
  after it confirms the jump, and a jump past `u16::MAX - 100` restarts immediately;
- **jitter** is the RFC 3550 smoothed interarrival estimate, `J += (|D| - J) / 16`, where
  `D` is the difference between two consecutive transit times;
- **fraction lost** is the loss since the previous report in 1/256 units, and **cumulative
  lost** is the signed 24-bit count, both clamped to their wire ranges.

Nothing is estimated. The report advertises only what arrived.

## Wire shape

`report(sender, now)` returns one compound packet: an 8-byte receiver-report header
(`0x80 | count`, payload type 201, length in 32-bit words, the sender's own SSRC) followed
by one 24-byte block per source — SSRC, loss, highest sequence, jitter, LSR, DLSR.

`MAX_SOURCES` is 8, so a full report is 200 bytes. The count field is five bits, so 31 is
the wire ceiling; eight is the practical ceiling for one voice call.

`sender_reports(packet, now)` reads the sender clocks out of a compound packet the caller
has already authenticated. The whole packet is validated before any clock is applied, so a
truncated tail cannot leave half the sources updated. Padding is only legal on the last
block and must leave the header intact. LSR is the middle 32 bits of the NTP stamp — the
low half of the seconds field and the high half of the fraction — and DLSR is the delay
since that report in 1/65536 s.

## Loss window

`LossWindow` is a bounded queue of the sequence numbers a receiver is missing, so a caller
can ask for them back. It records a gap of at most 64 packets, forgets the oldest entry
when full, and never grows past `MAX_SOURCES * 8`.

## Not wired

- Nothing sends a report. The caller owns the socket and the cadence; no scheduler exists.
- Nothing consumes `SenderReport` yet: there is no playout buffer that maps RTP time to
  wall time, so the clock is read and returned but not applied.
- `LossWindow` is not connected to a retransmission request, and Discord's video feedback
  message format is not implemented.
- Nothing here was exercised against a live Discord voice server. The fixtures are
  synthetic packets built in the tests.
