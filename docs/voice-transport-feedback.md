# Transport-wide arrival feedback

A receiver could already say how much it lost (`pc_voice::rtcp`), but not *when* each
packet arrived, so a sender could not tell a congested link from a lossy one.
`pc_voice::transport_feedback` adds the transport-wide feedback packet that carries that
information. Nothing here estimates bandwidth: the report advertises only authenticated
arrivals and the arrival times it measured.

## What it tracks

`TransportFeedback` keeps a bounded window of arrival times, indexed by the transport-wide
sequence number carried in the RTP header extension — not the per-stream RTP sequence.

- **`HISTORY` is 2048.** A sequence number further than that from the base restarts the
  epoch rather than growing the window.
- **A duplicate is ignored.** The first arrival is the one that describes the network; a
  retransmission says nothing new about it.
- **A gap longer than one second drops the epoch.** The old arrivals cannot be described
  any more, so they are counted as discarded rather than reported as loss. This is what
  stops a restarted transport sequence after inactivity from being read as permanently
  stale packets.
- **Arrivals older than one second are dropped before a report is built**, so a report
  never describes a packet the sender could no longer act on.

`take_discarded` returns how many arrivals were dropped without being described, so a
caller can tell a quiet transport from a broken one.

## Wire shape

`report(sender, now)` returns one RTPFB packet — `0x8f`, payload type 205, length in 32-bit
words, the sender's own SSRC — or `None` when there is nothing to describe.

The body is:

| Field | Bytes |
|---|---|
| media SSRC | 4, always zero: transport-wide feedback describes the transport, not one stream |
| base sequence number | 2 |
| packet status count | 2 |
| reference time | 3, in 64 ms units |
| feedback packet count | 1, wrapping |
| status vector | run-length encoded |
| receive deltas | one byte for status 1, two for status 2 |
| padding | to a 32-bit boundary |

The reference time is the first arrival rounded down to a 64 ms unit, so every delta is
measured from a value the receiver can reconstruct.

## Status encoding

Each status word carries a two-bit status in bits 13..12 and the run length minus one in
bits 11..0, with the run-length flag clear. Status 0 is "not received", 1 is "arrived with
a delta that fits one byte", 2 is "arrived with a larger or negative delta".

A run never exceeds `MAX_REPORT_PACKETS`, so one word always describes it. A report of 256
consecutive arrivals therefore costs two status bytes, not 64.

A delta that does not fit a signed 16-bit value stops the report there: the rest waits for
the next one rather than being described wrongly. In practice the one-second age bound
drops such an anchor first, so the branch is a guard rather than a path.

## Bounds

`MAX_REPORT_PACKETS` is 256 and `MAX_REPORT_BYTES` is 1047 — 8 header bytes, 12 body bytes,
at most two status bytes and two delta bytes per packet, and up to three padding bytes. A
full report fits one datagram well under the 1200-byte voice MTU.

## Not covered

- No bandwidth estimate, no pacing, no congestion controller. The report is input for a
  sender that does not exist yet.
- No RTP header extension parsing: the caller supplies the transport-wide sequence number.
- No encryption. The caller seals the packet with the same transport key as the media.
- Nothing sends a report and nothing consumes one. The socket and the cadence belong to
  the caller.
- Nothing is verified against a live Discord voice server. The fixtures are hand-computed
  from the wire format, not captured from a session.
