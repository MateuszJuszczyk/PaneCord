# Offline video RTP packetization, encrypted sending and depacketizing

`pc_voice::video` turns one encoded H.264 frame into the RTP packets that carry it, encrypts each packet with the transport AEAD the audio path uses, and sends it over a voice socket. It also takes a received datagram, decrypts it, reassembles the fragments into one encoded frame and hands that frame out. It holds no decoder, display path, jitter buffer beyond the reassembly bound, pacer, retransmission queue or encoder. Nothing here is verified against a live Discord voice server, and the app does not feed it frames or read frames from it: no encoder or decoder is wired in, and the live runtime attaches no video socket or transport key.

## Sending

`VideoStream` carries the per-stream state: `ssrc`, `payload_type`, `sequence`, `timestamp`, `timestamp_step`, `fragment_size` and `codec`. `VideoStream::new(ssrc, payload_type)` starts at sequence 0 and timestamp 0 with the default step and payload ceiling; `VideoStream::from_state` takes only the SSRC from the `VideoState` that the voice websocket already learns, leaving the ports and the sink-wants bitrate with the caller. `packetize(frame, out)` appends packets to `out` and returns how many it wrote. It never clears `out`, and it leaves `sequence` and `timestamp` untouched when it returns an error, so a rejected frame cannot desynchronise the stream.

`encode_video_header` writes the fixed 12-byte RTP header: version 2, the payload type, the sequence number, the timestamp, the SSRC and the marker bit. The audio path's `packet::encode_voice_header` fixes payload type 120 and clears the marker, so it cannot express a video packet; the video writer reuses its version, sequence, timestamp and SSRC bytes and replaces the payload-type byte rather than duplicating the layout. Payload types above 127 are masked by the writer and rejected by `packetize`.

A frame of at most `fragment_size` bytes becomes one packet with the marker set and the frame as the payload. A larger frame is fragmented as H.264 FU-A (or H.265 FU, when the stream's `codec` says so): the indicator byte is the original NAL header's forbidden and NRI bits with payload type 28, each fragment header carries the start bit on the first fragment, the end bit on the last and the original NAL type, and the fragment data follows. The marker bit is set on the last packet of the frame only. The sequence number advances by one per packet and wraps at 2^16; the timestamp is identical for every packet of a frame and advances by `timestamp_step` once per frame, defaulting to 3,000 ticks of the 90 kHz video clock, which is one frame at 30 frames per second. An empty frame writes no packets and advances nothing.

Every bound is a ceiling and exceeding one is an error, never truncation. `MAX_FRAME_SIZE` is 65,536 bytes and rejects an absurd frame before any arithmetic. `MAX_FRAGMENT_SIZE` is 1,200 bytes of RTP payload per packet, including any fragment header, and `MIN_FRAGMENT_SIZE` is 3 so a fragment always carries at least one byte; a `fragment_size` outside that range is rejected. `MAX_PACKETS` is 48, so a frame needing more fragments than that is rejected with `VideoError::PacketCount`; with the default fragment size the packet ceiling binds first, at 57,505 bytes, and the frame ceiling is the coarser outer bound. No allocation is sized from an untrusted length: packet buffers are sized from the bounded payload, and the frame is only read.

`encrypt_packet(sender, ssrc, packet)` is the only encryption entry point. It refuses a zero SSRC, refuses a packet that is not valid RTP, refuses a packet whose clear header carries a different SSRC, and then delegates to `aead::Sender::encrypt` — the same RTP-size construction, counter encoding and nonce handling the audio path uses. There is no second scheme and no video-specific key derivation: the video SSRC is authenticated as part of the clear header that becomes the AEAD associated data. A packet that fails to encrypt is returned as `SendError::Crypto` and is never sent in the clear. Refusals happen before encryption and consume no nonce.

`send_frame(socket, sender, stream, peer, frame)` packetizes the frame, encrypts every packet and sends each one to `peer`. It returns the number of packets sent. It refuses with its own error before touching the socket when the stream has no SSRC (`SendError::UnknownSsrc`), when the peer port is zero (`SendError::Port`), or when the packetizer rejects the frame (`SendError::Packet`, carrying the `VideoError`). A frame that would exceed `MAX_PACKETS` is therefore rejected before any encryption. A short write or a socket error is `SendError::Transport`. The only await is the socket send itself; nothing else blocks the caller.

`VideoSender` bundles a socket, a `VideoStream` and the peer built from the discovered voice address and `VideoState::port`. `VideoSender::new` refuses an unknown SSRC and a zero port, so a sender cannot exist without the signalling it needs. It deliberately does not own a transport key: `send_frame` takes `&mut aead::Sender`, so the caller passes the same sender the audio path uses and both streams advance one nonce counter. Giving video its own sender over the same key would reuse nonces and is not supported.

`VideoState::is_sendable` reports whether a learned SSRC and a nonzero RTP port are both present; it is the readiness check a caller should use before building a `VideoSender`.

## Receiving

`is_video(datagram, ssrc)` classifies an incoming datagram without decrypting it: the RTP header is clear, so it reads the SSRC from it. A datagram that carries another SSRC, that is not valid RTP, or that is checked against a zero SSRC is simply not ours. That is not an error and the caller routes it elsewhere, typically to the audio path.

`VideoReceiver::new(ssrc, mode, key, encoding)` builds the receive side for one remote video SSRC. It owns exactly one `aead::Receiver` for that SSRC and key, as `docs/voice-aead.md` requires, plus a single reassembly buffer and a bounded queue of completed frames. A zero SSRC is refused with `ReceiveError::UnknownSsrc`, so a receiver cannot exist without the signalling it needs.

`receive(now, datagram)` decrypts the datagram with the same AEAD the audio path uses and feeds the plaintext payload to the reassembler. It returns whether the datagram completed a frame, which is then queued for `drain`. `now` is caller-provided monotonic milliseconds, the same convention `VoiceMachine::step` uses. A datagram carrying another SSRC returns `Ok(false)` before any decryption, so it consumes no nonce. A datagram that is not valid RTP is `ReceiveError::Malformed`; a datagram that fails authentication is `ReceiveError::Crypto`. Neither panics and neither emits a frame.

The receiver reads the payload types of the codec it was built for. `VideoReceiver::new` reads H.264; `with_codec` switches it, because the two codecs disagree about what a payload type means — byte `0x78` is a STAP-A in H.264 and an unrelated unit type in H.265.

For H.264, a payload whose type is 24 is a STAP-A aggregation: the units that follow the indicator byte are each a two-byte length and a unit, and the frame is emitted as Annex-B with a four-byte start code before each unit. A payload whose type is 28 is an FU-A fragment: the start bit begins a frame, the end bit completes it, and the reconstructed NAL header is the indicator's forbidden and NRI bits with the fragment header's type. Any other type is a single NAL unit packet and is the whole frame.

For H.265, a payload whose type is 48 is an AP aggregation with a two-byte payload header, and a payload whose type is 49 is an FU fragment with a two-byte payload header and its own header byte; the reconstructed NAL header is the payload header's forbidden bit with the fragment header's type, followed by the payload header's second byte, which carries the layer id and temporal id. Any other type is a single NAL unit packet.

An aggregation payload that runs past its own length, that names a zero-length unit, or that carries no unit at all is refused and emits nothing, rather than being truncated into a frame a decoder would misread.

The reassembler handles:

- a single-packet frame, emitted as soon as it arrives;
- a fragmented frame, reassembled in order and emitted on the end fragment;
- a fragment out of order, which drops the partial frame rather than emitting a corrupt one;
- a fragment with no start, which is ignored because it cannot be reassembled;
- a frame whose end fragment never arrives, which is dropped once the time bound passes;
- a duplicate sequence number, which is ignored — the transport replay window rejects a retransmitted datagram, and a re-encryption of the same sequence number is rejected by the reassembler's last-sequence check;
- a sequence number that wraps at 2^16, because the expected sequence advances with `wrapping_add`.

Every receive bound is a ceiling and exceeding one drops the frame, never truncates it. `MAX_REASSEMBLY_FRAGMENTS` is 48, matching `MAX_PACKETS`, so a frame needing more fragments than the sender could produce is dropped. `MAX_FRAME_SIZE` is also the reassembly buffer ceiling, so a peer that keeps sending fragments cannot grow it past 65,536 bytes. `MAX_REASSEMBLY_TIME_MS` is 500 milliseconds, measured from the first fragment, and is checked on each arriving datagram; a partial frame that never completes is released on the next datagram or when the receiver is dropped. `MAX_QUEUED_FRAMES` is 8, and a full queue drops the oldest frame so a caller that stops draining loses stale frames instead of growing memory. No allocation is sized from an untrusted length: the buffer grows by the fragment payload it just authenticated, and the ceiling is checked before the copy.

`drain()` takes every frame completed since the last call and empties the queue. Each frame is returned once, with the SSRC and the RTP timestamp every packet of it carried.

Completed frames are queued in timestamp order, not arrival order, so a frame that arrives after a later one is still handed out in the order it was captured. The comparison is the signed difference of the two timestamps rather than the raw values, so a clock that wraps does not put the later frame first. A second frame for a timestamp already queued is dropped and the first copy wins, because one timestamp is one picture. There is no hold-back deadline: a frame that arrives after its successors were already drained is still late, and the queue ceiling still drops the earliest frame when it is full.

`driver::receive_video(socket, receiver, now, buffer)` is the socket seam: it reads one datagram, drops it when `is_video` says it is not ours, and otherwise feeds it to the receiver. It returns whether a frame completed. A datagram that was ours but failed to decrypt or parse is `DriverError::Video`, so a caller can log it and keep reading; a foreign datagram is `Ok(false)` and is not an error.

## The FFI seam

`pc-ffi` exposes `receive_voice_video_frames(generation)` as a non-blocking drain returning `Vec<VoiceVideoFrame>`, where each record carries the generation, the user id, the RTP timestamp and the encoded bytes. It mirrors `receive_voice_pcm_per_user`: it returns an empty list for a stale generation, for a call that is not active, for a call that has failed, and for a runtime that has disconnected. Frames whose SSRC has no known user are dropped, as on the audio path. It returns an empty list while no `VideoReceiver` is attached, which is the current state: the live runtime owns no video socket or transport key, so nothing feeds it. `submit_voice_video_frame` is the matching send seam and reports that the video transport is not ready for the same reason.

## Not covered

Covered: H.264 and H.265 single NAL unit packets, STAP-A and H.265 AP aggregation, FU-A and H.265 FU fragmentation, depacketization of all four, RTP-size AEAD of each packet, sending over a `driver::Datagram`, and reassembly of received fragments into one encoded frame. Not covered: decoding, display, MTAP aggregation, FU-B, the VP8 and VP9 payload descriptors, AV1, RTP header extensions, padding, FEC, RTX, RTCP, and any codec negotiation or payload-type assignment — the caller supplies the codec and the payload type. `packetize` still treats its input as exactly one NAL unit; a caller that hands over an access unit with several NAL units must use `packetize_h264_access_unit` or `packetize_h265_access_unit`. A single NAL unit whose type happens to be 28 (H.264) or 49 (H.265) is indistinguishable from a fragment, which is inherent to the payload format.

Still missing: peer validation, pacing, congestion control driven by the sink-wants bitrate, retransmission, RTCP, keyframe and parameter-set handling, DAVE frame encryption, a jitter buffer, a decoder and a display path. Sequence wrap is not a transport nonce strategy. The receive path is not attached to any socket, so no frame has ever been received from a real peer.

## Provenance

Original implementation from the documented wire format; no upstream code copied. Checked against [RFC 6184](https://www.rfc-editor.org/rfc/rfc6184) for the single NAL unit and FU-A layouts, the start and end bits and the marker rule, [RFC 3550](https://www.rfc-editor.org/rfc/rfc3550) for the fixed header, sequence and timestamp semantics, and Discord's pinned [voice documentation](https://github.com/discord/discord-api-docs/blob/36adecb2e0bbbf500c430147ef4acbe9aa1a389e/developers/topics/voice-connections.mdx) for the video SSRC and sink-wants signalling that feeds `VideoStream::from_state`. The transport AEAD construction is the one described in `docs/voice-aead.md`. Fixtures are synthetic and do not verify interoperability with Discord or with any H.264 depacketizer.

## Access units with several NAL units

`packetize` treats its input as exactly one NAL unit. A keyframe is usually not: it carries
an SPS, a PPS and an IDR slice, and fragmenting that blob with FU-A produces a stream a
receiver cannot depacketize.

`packetize_h264_access_unit` splits an Annex-B frame with `video_codec::nals` and plans the
packets before writing any:

- units that fit together in one payload are aggregated into a **STAP-A** packet (type 24),
  one indicator byte followed by a two-byte length and the unit for each member;
- a unit that fits a packet on its own but not in the current aggregate is sent as a plain
  single-NAL packet;
- a unit larger than the payload ceiling is fragmented with **FU-A**, as before.

A frame with no start code, or with exactly one NAL unit, is handed to `packetize`
unchanged, so a caller that already passes a single unit sees no difference.

The marker bit is set on the last packet of the frame only, the sequence advances per
packet and the timestamp once per frame. A plan that would exceed `MAX_PACKETS` is refused
with `VideoError::PacketCount` before anything is written, so the stream is untouched.

## H.265 access units

`packetize_h265_access_unit` runs the same plan with the H.265 payload layout, which differs
in three places: the NAL header is two bytes rather than one, the aggregation payload header
is two bytes rather than one, and the fragmentation payload header is two bytes plus its own
header byte rather than one plus one. The aggregation payload type is 48 and the
fragmentation payload type is 49.

The aggregation header repeats the first unit's forbidden bit and its layer and temporal id,
so a receiver can attribute the packet before it parses the units. The fragmentation header
repeats the forbidden bit and the layer and temporal id, and its own header byte carries the
start and end flags and the original unit type, exactly as FU-A does.

`VideoStream::with_codec`, `VideoSender::with_codec` and `VideoReceiver::with_codec` set the
codec; all three default to H.264, which is what the app's encoder produces. `send_frame`
normalizes an H.264 SPS before encrypting it and leaves another codec's frame alone, because
the rewrite reads H.264 NAL headers.

Not covered: the DONL field that an H.265 aggregation packet may carry for decoding order,
MTAP, FU-B, and any codec other than H.264 and H.265.
