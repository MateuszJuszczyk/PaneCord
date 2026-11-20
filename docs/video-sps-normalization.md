# H.264 sequence parameter set normalization

Updated 2026-11-19. The video send path rewrites the SPS of every frame before it
is encrypted. Implemented and covered by offline tests; nothing here was exercised
against a live Discord voice server or a real H.264 decoder.

## Why

A receiver that forwards video rewrites the VUI of an SPS it is about to pass on.
That rewrite changes bytes inside a frame that has already been authenticated, so
the tag no longer verifies and the frame is dropped. The sender avoids this by
normalizing the SPS first: once the VUI is already in the form the receiver would
produce, the rewrite is a no-op and the tag survives.

The normalized form is the bitstream-restriction subset with reordering disabled:

| Field | Value |
|---|---|
| `vui_parameters_present_flag` | 1 |
| the eight VUI presence flags | 0 |
| `bitstream_restriction_flag` | 1 |
| `motion_vectors_over_pic_boundaries_flag` | 1 |
| `max_bytes_per_pic_denom` | 2 |
| `max_bits_per_mb_denom` | 1 |
| `log2_max_mv_length_horizontal` | 16 |
| `log2_max_mv_length_vertical` | 16 |
| `max_num_reorder_frames` | 0 |
| `max_dec_frame_buffering` | the SPS's own `max_num_ref_frames` |

## Module (`pc-voice/src/video_sps.rs`)

```rust
pub const MAX_FRAME: usize = 2 * 1024 * 1024;
pub const MAX_SPS: usize = 4_096;
pub const MAX_NAL_UNITS: usize = 2_048;

pub enum SpsError { FrameSize, NalCount, NalUnit, SpsSize, Bitstream }

pub fn normalize(frame: &[u8]) -> Result<Cow<'_, [u8]>, SpsError>
pub fn normalize_nal(nal: &[u8]) -> Result<Cow<'_, [u8]>, SpsError>
```

`normalize` takes an Annex-B frame: it must begin with a start code, and every NAL
unit in it is checked. `normalize_nal` takes one bare NAL unit, which is the form
`VideoStream::packetize` accepts. Both return `Cow::Borrowed` when there is nothing
to change, so the common case copies nothing.

The parser follows H.264 §7.3.2.1 for the sequence parameter set syntax and §E.1
for RBSP trailing bits and emulation prevention. It is strict on purpose: an SPS it
cannot fully account for is an error, because a half-rewritten parameter set is
worse than an unrewritten one. Every bound the syntax allows is checked — level,
chroma format, bit depths, scaling lists, picture order count type, reference
count, and the HRD parameter counts.

## Send path

`send_frame` normalizes before it packetizes:

```rust
if frame.is_empty() {
    return Ok(0);
}
let frame = video_sps::normalize_nal(frame).map_err(SendError::Sps)?;
let count = stream.packetize(&frame, &mut packets)?;
```

An empty frame is answered before normalization, so it still sends nothing and
reports zero. A frame the normalizer rejects is `SendError::Sps` and nothing is
encrypted or sent, so the sequence and timestamp do not advance.

## Known gaps

- **The packetizer still assumes one NAL unit per frame.** `normalize` handles a
  whole Annex-B access unit, but `packetize` would treat such a frame as a single
  NAL unit and produce a stream a receiver cannot depacketize. Splitting an access
  unit into NAL units is the caller's job and is not implemented.
- **No receive-side hold-back.** `VideoReceiver` queues completed frames in
  timestamp order, but it releases them on `drain` rather than waiting a deadline
  for a missing earlier frame. There is no NACK, no retransmission window and no
  transport feedback.
- **No AV1 or H.265.** Only H.264 single NAL unit packets and FU-A fragmentation.
- **Nothing verified against a real encoder or decoder.** The fixtures are built
  field by field by a test bit writer, not captured from VideoToolbox, and no
  rewritten SPS has been fed to a decoder.
- The UI was not visually verified in this batch; screen capture is unavailable in
  this environment.
