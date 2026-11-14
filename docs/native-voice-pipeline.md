# Native synthetic voice pipeline

`PaneCordDave` depends locally on `PaneCordAudio`. After a real DAVE roster is established, `DaveSession.voiceSender(userID:ssrc:)` creates an owned Opus encoder and DAVE sender; `voiceReceiver(userID:)` creates an owned DAVE receiver and Opus decoder. Send takes exactly 960 interleaved stereo frames of finite Float PCM at 48 kHz; receive returns interleaved stereo PCM. The caller must supply an authenticated sender identity and nonzero local SSRC. Each object serializes its own codec and media operations; the DAVE operation also takes the session lock. Only one public sender can be created per session generation; the reservation remains even if creation fails or the sender is dropped, preventing accidental reuse of sender state. Receivers should likewise have a single owner per stream. These objects retain the session and their own ratchet. Signaling, reset, or reinitialization invalidates old handles; recreate them after successful negotiation. A concurrent reset may occur between encoding and encryption, in which case encryption fails and the encoded frame is discarded.

The existing fixture negotiates two real libdave participants and tests bidirectional synthetic PCM through Opus and DAVE, modified ciphertext, input bounds and stale handles across a new epoch and reset. Audio is lossy; the test checks duration, finite samples and energy. Run:

```sh
./scripts/swiftw test --package-path native/PaneCordDave --scratch-path /tmp/panecord-voice-pipeline-build
```

Integration remains to be implemented: a Swift/native owner must retain these handles for the active DAVE generation, coordinate session signaling and replacement, and expose bounded operations and errors through an explicit Rust/FFI bridge. Rust's `TransportOwner` must gate use on Control Ready and the matching native DAVE epoch, authenticate the sender-to-SSRC mapping, send DAVE ciphertext through transport AEAD, and reverse that order on receive. On readiness loss, epoch change, reset or teardown, fence queued work and discard old handles before admitting new frames. Define FFI buffer ownership, cancellation, error mapping, queue limits and threading before wiring it. No devices, UDP, FFI, app runtime or live interoperability are exercised here.


`VoiceReceiver.concealLoss()` now provides fixed 20 ms PLC guarded by the receiver lock and the active native DAVE generation under the session lock. Decode keeps DAVE authentication, native generation validation and Opus state mutation inside that same session lock. Reset/rekey cannot interleave between the readiness check and decoder mutation. Control readiness and SSRC authentication remain outer-owner responsibilities; there is still no live playout/device integration.
