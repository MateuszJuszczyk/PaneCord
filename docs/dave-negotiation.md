# Standalone DAVE negotiation and media

`native/PaneCordDave` binds pinned libdave `b5463c443df74db75a713c775b09a847621e6d62` against the supported OpenSSL 3.5.9 build. It is not linked to the app or voice transport. Its media API remains internal and experimental.

The Swift test creates two sessions and negotiates a real group through Swift signaling methods, then encrypts and decrypts synthetic Opus through Swift. It checks modified ciphertext rejection, sender identity, an additional member and epoch, stale media invalidation, recognized-user removal and reset. A test-only external sender and proposal/commit splitter derive from the pinned MIT-licensed upstream fixture; see `native/PaneCordDave/THIRD_PARTY_NOTICES`. No test helper participates in session or media operations. A synthetic third member triggers the epoch change; cross-peer media after rekey is tested; actual MLS member removal is not tested.

The C header describes commit roster IDs as the roster after the commit, but the pinned implementation `Session::ReplaceState` returns a change map: additions or signature changes carry a nonempty signature and removals an empty signature. The wrapper uses those signatures to update its roster, without exposing or authenticating them as identities. Welcome starts a fresh roster. Signaling that may change state invalidates media conservatively, including failures and ignored commits. Each sender or receiver retains its own borrowed ratchet; senders require the initialized local identity. Handles retain their session, and calls serialize on its lock. Session reset and replacement invalidate prior media.

```sh
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk ./scripts/swiftw test --package-path native/PaneCordDave --scratch-path /tmp/panecord-dave-implementation
```

This offline fixture is not a production SFU identity and does not establish live Discord interoperability, identity verification, audio-device behavior, or voice integration. Upstream logging is suppressed process-wide; coordinate the global log sink before integration. See [supported build](dave-supported-build.md) and [two-peer reproduction](dave-two-peer.md).
