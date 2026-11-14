# Voice integration progress

The Swift fixture now creates a real MLS remove proposal for leaf 1 in epoch 2. The remaining member applies the commit, checks the roster and rekeys; a receiver retained by the removed member rejects newly encrypted media. The test does not establish the third member from its welcome or verify its reception after removal.

`pc-voice::driver::UdpDatagram` implements the existing bounded discovery adapter using a real Tokio UDP socket. Its loopback test exercises request and response over actual local UDP. Existing AEAD, replay and control tests remain offline. This is not a complete media transport: media send/receive ownership, queues, receiver routing, and lifecycle are still missing.

Integration patch needed outside this ownership:

1. On `Control::Event::Discover { generation, socket_epoch, peer, ssrc }`, bind one UDP socket for that generation, run `driver::discover` with a deadline, and return its `into_input(generation, socket_epoch)` through `Command::Signal`. Cancel and drop stale discovery work on replacement or shutdown. Preserve the socket for media.
2. On `Event::Key`, use `aead::SenderOwner` to install fresh keys and retain the same owner across resume and generation changes; handle rejected installs and exhaustion. The owner retains up to 256 raw keys and fails closed at capacity. Its protection lasts only as long as that owner: external code or a new owner can reconstruct the same key, so lifecycle ownership remains essential. Maintain bounded per-SSRC receiver state with replay windows; authenticate before dispatching media. Define behavior for exhaustion, overflow, unknown SSRC and oversized datagrams; do not let packet floods starve control.
3. Gate send and playback on `Phase::Ready` and real DAVE state. Connect the internal DAVE frame encryption to Opus before transport AEAD, reverse on receive, with authenticated sender/SSRC mapping and epoch fencing. Extend FFI and app ownership only after those semantics are specified.
4. Add deterministic loopback end-to-end tests for discovery, encrypted bidirectional media, reordering, replay, tampering, queue limits, cancellation, resume and nonce exhaustion. Then implement device capture/playback, jitter buffering, speaking state and reconnection. Video and screenshare need separate codec, capture, transport, synchronization and DAVE integration work.

Verification: `scripts/swiftw test --package-path native/PaneCordDave --scratch-path /tmp/panecord-dave-task` passed 5 tests; `CARGO_TARGET_DIR=/tmp/panecord-voice-target cargo test --offline -p pc-voice` passed 35 tests. No account, audio devices, Keychain or live cache used. Loopback does not verify Discord interoperability.

The offline AEAD sender owner preserves nonce counters across resume, rejects current and historical raw keys regardless of mode, encoding or generation, and fences stale generations. It does not implement UDP media or FFI integration.

## Bounded UDP media owner

`pc_voice::media::MediaSession` owns one discovered socket and one fixed generation/key epoch. It encrypts complete RTP packets with the existing RTP-size AEAD, filters the actual peer and known SSRCs, authenticates before delivery, and keeps a replay window per receiver. Both queues have capacity 32; at most 64 receiver SSRCs are accepted. A full outbound queue returns an error without encrypting the rejected frame. A full inbound queue is terminal and buffered playback is rejected. Oversized/truncated datagrams are discarded using a max-size-plus-one buffer. Send operations require a full datagram and have a one-second deadline; shutdown interrupts blocked I/O. The loop yields and uses fair selection to avoid monopolizing the runtime under traffic.

`MediaKeys` retains sender history and a separate bounded receive-key history across explicit shutdown/replacement. A replacement requires a newer generation/key epoch and fresh send/receive keys. This prevents resetting replay windows by reopening an old receive key. `SenderOwner` rejects raw-key reuse independently of mode or counter encoding, and fails closed at 256 keys rather than evicting history. Keep the same `MediaSession` during WebSocket resume; explicit shutdown returns `MediaKeys` for fresh-key replacement. Drop aborts the worker and loses history: it ends this owner lifetime and does not authorize reusing old keys in a new owner. Receiver keys and SSRC mappings must come from authenticated control state; this module does not establish those identities.

The transport boundary has a real bidirectional localhost test and deterministic tests for tampering, replay, unknown SSRC, wrong peer, truncation, queue limits, stale frames, blocked-send cancellation, receiver overflow, Drop and key-history preservation. It is not wired into `Control`, DAVE/Opus, FFI, devices or UI, and does not prove Discord interoperability. The caller must gate capture/send/playback on real voice and DAVE readiness. Control runs outside this worker; no callback from UDP blocks its heartbeat processing.

Integrated offline gate: 42 `pc-voice` tests passed, including five UDP/media-owner regressions. The full Rust workspace passed 188 tests and strict all-target/all-feature Clippy. The Swift DAVE package passed all five tests, including actual MLS removal. These results do not cover device or Discord interoperability.


## Control-event lifecycle owner

`pc_voice::owner::TransportOwner` now consumes ordered Control Join/Discover/Key/InitDave/State/Leave/failure events. Discovery runs in its own cancellable task and returns a tagged `Command::Signal` without blocking Control's heartbeat loop. Media configuration must match the accepted endpoint, local SSRC, mode and transport key; authenticated remote SSRC/key mapping and the counter convention remain explicit caller inputs.

Both native DAVE readiness for the active DAVE epoch and Control's Ready phase are required before send/playback. Native readiness is an assertion boundary, not an implementation of libdave. During resume or DAVE readiness loss the media worker is suspended, preserving sender nonce and receiver replay state. Readiness revisions fence queued frames, discard stale playback and cancel a blocked send without reusing its consumed nonce. New DAVE epochs wait for a new native callback and Control Ready; stale generation/epoch callbacks are rejected.

Leave, failed state and transport faults cancel discovery and stop media. Retirement stays in an owner field until joined, preserving key history even if awaiting cleanup is cancelled. A terminal UDP fault exposes an abort command; the outer owner must poll faults and route abort plus main-gateway Leave. Caller event forwarding and that top-level task are not implemented by this module. Drop ends the history lifetime and must not be followed by reusing old key bytes in a fresh owner.

Lifecycle tests cover discovery cancellation/stale events, endpoint/key mismatch, native-versus-Control readiness, suspended queued frames, resume and DAVE rekey without counter reset, leave/guild fencing, historical-key rejection and short-datagram teardown. `pc-voice` now passes 45 offline tests and strict crate Clippy. Devices, native DAVE/Opus composition, FFI/UI and live Discord interoperability remain unimplemented.
