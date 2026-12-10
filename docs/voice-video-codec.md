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

## A frame with no start code is one unit

`nals` reports nothing for a frame with no start code, which is the right answer for a
frame that is not Annex-B at all. Inspection cannot use that answer, though: a single-unit
RTP payload arrives bare, so a keyframe sent as one packet would go unrecognised and a
playout queue that was reset would wait for a keyframe forever.

`is_keyframe` and `has_parameter_sets` therefore read through `units`, which falls back to
the whole frame as one unit when `nals` finds no start code. The fallback is not a guess
about the format: a bare frame is exactly one unit by construction, and the header check
then reads its first byte as a NAL header.

The encoder emits length-prefixed NAL units, not Annex-B. Such a frame is now read as one
unit whose first byte is a length, so `is_keyframe` returns false because a length byte is
not a picture header — the same answer as before, for a different reason. Reporting a
keyframe because a length byte happens to look like a NAL header would still be wrong, and
the conversion belongs to whoever packetizes the frame.

One unit can never carry both parameter sets, so `has_parameter_sets` is always false for a
bare frame. That is correct: a frame that carries only an SPS is not a frame a decoder can
start from.

## Integration

`VideoFrame::is_keyframe(codec)` and `VideoFrame::has_parameter_sets(codec)` forward to the
codec, because the receiver does not know which codec the call negotiated. The caller
supplies it.

## Receiving H.265 on a live call

The live path offers H.265 receive-only. When the app reports hardware HEVC decode
(Swift's `VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)`, passed through
`set_voice_hevc_receive` before joining), the voice connection advertises `H265` with
payload type 103 and RTX 104 ahead of `H264` (101/102) in SelectProtocol, with
`encode: false`. Without the report the offer is the H.264-only list it always was.
Sending stays H.264 in every case.

Received packets are routed by their advertised payload type, independently of the
session's outgoing `video_codec`: songbird tags each packet with its codec (restoring
RTX packets to the primary stream first) and `pc-voice`'s call assembly reassembles
the access unit in that codec's RTP layout — H.264 STAP-A/FU-A, or H.265 aggregation
(48), fragmentation (49) and single NAL units (types 0–47). A forward packet in the
other codec retires the source's buffered unit. The reassembled Annex-B frame is the
exact byte string the sender's DAVE encryptor saw, so H.265's unencrypted ranges
(whole non-VCL units, VCL two-byte headers) decrypt through the same `dave.decrypt`
call as H.264. Frames cross the FFI with their codec name and Swift decodes them with
VideoToolbox (`CMVideoFormatDescriptionCreateFromHEVCParameterSets` from VPS+SPS+PPS);
a codec switch on one participant retires that participant's decode session.

AV1 was checked on the development Mac: `VTIsHardwareDecodeSupported` for AV1 is
false there, so AV1 is not advertised or routed. Live H.265 reception against a real
Discord call is unverified; the offline tests cover encrypted reassembly/DAVE
round-trips (Rust) and a real encoded HEVC keyframe through format-description
creation and decode (Swift).

## Not covered

- No AV1 or VP9 inspection. H.264 and H.265 only.
- No SPS/PPS content parsing: the bounds of a parameter set are not read, so a frame is
  never rejected for carrying an out-of-range profile or level.
- No access-unit boundary detection beyond the Annex-B start codes. A frame that is not
  Annex-B is still assumed to be one NAL unit.
- Nothing here is verified against a live Discord voice server or a real H.264/H.265
  decoder. The fixtures are synthetic.
