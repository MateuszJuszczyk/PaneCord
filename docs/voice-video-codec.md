# Video codec inspection

The packetizer and the receiver both need to answer two questions about a frame without
decoding it: is this a recovery point, and does it carry the parameter sets a decoder needs
before it can start. `pc_voice::video_codec` answers both from the Annex-B NAL headers.

## What it recognises

`VideoCodec` has two variants, `H264` and `H265`, and `from_name` matches the signalling
name case-insensitively (`H264`, `H265`, `HEVC`). `name` returns the canonical spelling.

AV1 is deliberately absent. Its frame header is an OBU stream rather than NAL units, so
`from_name("AV1")` returns `None` instead of a codec that would silently report every frame
as a non-keyframe. A caller that sees `None` knows it has no inspector for that call.

## Keyframes

`is_keyframe(frame)` walks the NAL units and returns true if any of them is a recovery
point:

| Codec | Accepted NAL types |
|---|---|
| H.264 | 5 — IDR slice |
| H.265 | 16–21 — BLA_W_LP, BLA_W_RADL, BLA_N_LP, IDR_W_RADL, IDR_N_LP, CRA_NUT |

H.265 accepts the BLA and CRA types as well as IDR because all three are points a decoder
can start from. A parameter set is not a picture and never counts.

## Parameter sets

`has_parameter_sets(frame)` requires the full set, not any one of them:

- H.264 needs an SPS (type 7) **and** a PPS (type 8);
- H.265 needs a VPS (type 32), an SPS (type 33) **and** a PPS (type 34).

A frame with a PPS but no SPS returns false, because a decoder cannot start from it.

## NAL splitting

`nals(frame)` yields each unit without its start code. Both the three-byte `00 00 01` and
the four-byte `00 00 00 01` form are accepted, and the four-byte form is checked first so a
`00 00 00 01` is not read as a three-byte code preceded by a stray zero.

A unit shorter than `minimum_nal` is skipped rather than yielded — one byte for H.264, two
for H.265, because an H.265 NAL header is two bytes. This is what stops a truncated tail
from being read into the next unit's header.

## Length-prefixed frames are not Annex-B

The encoder emits length-prefixed NAL units, not Annex-B. A frame that was never converted
therefore has no start code and `nals` yields nothing, so `is_keyframe` returns false. That
is the correct answer: the bytes are not inspectable in this form, and reporting a keyframe
because a length byte happens to look like a NAL header would be worse than reporting none.
The conversion belongs to whoever packetizes the frame.

## Integration

`VideoFrame::is_keyframe(codec)` and `VideoFrame::has_parameter_sets(codec)` forward to the
codec, because the receiver does not know which codec the call negotiated. The caller
supplies it.

## Not covered

- No AV1 or VP9 inspection.
- No SPS/PPS content parsing: the bounds of a parameter set are not read, so a frame is
  never rejected for carrying an out-of-range profile or level.
- No access-unit boundary detection. A frame is still assumed to be one NAL unit by the
  packetizer; this module can see several, but nothing consumes that yet.
- Nothing here is verified against a live Discord voice server or a real H.264/H.265
  decoder. The fixtures are synthetic.
