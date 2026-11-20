# Sender-side RTCP feedback

A receiver can ask for a keyframe, ask for missing packets, and report the loss and bitrate
it measured. `pc_voice::feedback` builds those requests and reads them back out of a
compound packet the caller has already authenticated. Nothing here estimates anything:
every field is what the peer put on the wire.

## Building a request

`pli(sender, media)` is a 12-byte picture loss indication — PSFB, format 1, the sender's
own SSRC and the media SSRC. It says "I cannot decode, send me a keyframe".

`fir(sender, media, sequence)` is a 20-byte full intra request — PSFB, format 4, with one
8-byte entry naming the SSRC to refresh and a command sequence number the peer echoes back,
so a repeated request is not mistaken for a new one.

`KeyframeRequests` rate-limits them. A keyframe takes time to produce, so a receiver that
asked on every lost frame would only add load to a link that is already struggling. The
default gap is 500 ms; a permitted request starts the next interval, so asking twice in a
row is refused the second time.

## Reading a request

`parse_feedback(compound, video_ssrc)` walks a compound packet and returns what the peer
said about our stream:

| Field | Source |
|---|---|
| `loss` | the highest fraction lost any SR or RR block named for our SSRC, in 1/256 units |
| `keyframe` | a PLI or a FIR naming our SSRC |
| `nacks` | the sequence numbers a NACK named for our SSRC, in the order given |
| `bitrate` | the lowest REMB bitrate naming our SSRC, in bits per second |

A request for another SSRC is not a request for ours, so it contributes nothing.

## Validation

A malformed packet anywhere in the compound discards all of it, including the packets
before it: a truncated tail must not leave half the feedback applied.

- every packet needs at least four bytes, version 2, and a payload type in 192–223;
- the length field must not run past the buffer;
- padding is only legal on the last packet, must be non-zero, and must leave the header
  intact;
- a NACK with no entry names nothing, so it is malformed;
- a REMB must be exactly `20 + 4 × count` bytes, and its exponent must not overflow;
- a compound larger than `MAX_COMPOUND_BYTES` (1200) is refused, and so is a zero SSRC.

A peer cannot ask for more than `MAX_NACKS` (128) sequence numbers; the rest is truncated
rather than trusted.

## Not covered

- No REMB sender and no bandwidth estimate of our own. The bitrate is read, not acted on.
- No encryption. The caller authenticates the datagram and passes the decrypted compound.
- No retransmission. A parsed NACK names packets; nothing resends them.
- Nothing sends a PLI or a FIR and nothing consumes a parsed one. The socket and the
  cadence belong to the caller.
- Nothing is verified against a live Discord voice server. The fixtures are hand-computed
  from the wire format, not captured from a session.
