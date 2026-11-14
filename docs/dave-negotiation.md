# DAVE native negotiation work in progress

The standalone `PaneCordDave` package binds libdave at revision
`b5463c443df74db75a713c775b09a847621e6d62`. It is not connected to the app,
a voice socket, or audio. No real account or live service was used. Do not
advertise DAVE or link this archive into the app on the basis of this work.

The session wrapper serializes API calls, suppresses the process-global libdave
log sink (which must not be replaced by another libdave user), validates IDs,
bounds signaling inputs to 1 MiB and roster outputs to 4096 IDs, copies and
frees owned C outputs, and tracks recognized users for removal on reset. Each
initialization replaces the upstream session because upstream reset retains the
external sender. A key package confirms initialization produced observable
output; it does not establish an MLS group or media readiness. An MLS failure
callback poisons the session until reinitialization. Callbacks only set a
separate flag and never reenter the session lock. Proposal outputs, commits,
and welcomes are exposed, but have not been exercised through a valid group.

**Remaining before integration:** implement roster signatures and owned ratchet,
Opus encryptor and decryptor wrappers, fail-closed epoch/rekey and participant
removal handling, and a two-local-peer test using a test-only external sender
adapted from libdave's MIT-licensed `cpp/test/external_sender.*` and
`cpp/test/capi/external_sender_wrapper.*`, retaining provenance and notices.
Exercise encryption, decryption, tampering, rekey, removal and reset. Test
results must not be mistaken for production server identity or live Discord
interoperability. Upstream's header says both media ratchet inputs are borrowed;
the pinned implementation copies them, but the wrapper must retain their
owners according to the published contract. No media API is supplied yet.

## Dependency replacement

The legacy archive used unsupported OpenSSL 3.0.7. The package now selects `build/dave-supported` with pinned OpenSSL 3.5.9 LTS; see [supported build](dave-supported-build.md). Root reran all nine upstream C API tests, including two-peer negotiation and Opus encryption/decryption, against the replacement, then ran all three Swift wrapper tests successfully. This removes the identified old-OpenSSL dependency blocker for the standalone package; it does not complete Swift media wrappers or establish live interoperability. Reassess dependencies before shipping an app binary.

Standalone check (requires the separately built static archive):

```sh
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk ./scripts/swiftw test --package-path native/PaneCordDave --scratch-path /tmp/panecord-dave-work
```
