# Offline libdave two-peer reproduction

The standalone test harness `native/PaneCordDave/Tests/UpstreamCAPI/run.sh` compiles the **unmodified** C API tests and external-sender helper from the existing `build/dave-supported/source` checkout of official libdave at `b5463c443df74db75a713c775b09a847621e6d62`, and links the existing `build/dave-supported/lib/libPaneCordDaveDependencies.a`. It checks the source revision and changes to the files used by the test. The upstream sources are MIT licensed; the copyright and license are retained in `native/PaneCordDave/THIRD_PARTY_NOTICES`. The helper and test are never part of the Swift product.

```sh
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk native/PaneCordDave/Tests/UpstreamCAPI/run.sh
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk ./scripts/swiftw test --package-path native/PaneCordDave --scratch-path /tmp/panecord-dave-swift-two-peer
```

The first command needs the existing pinned build, its installed headers and archive; it does not rebuild or modify them. It compiles into a temporary directory and discards upstream output because libdave can log MLS material. On this machine all nine upstream tests passed. `TestSession` constructs a synthetic external sender and two actual local sessions, adds the second peer by proposal, applies the commit and welcome, checks both rosters and their signatures, compares epoch authenticators and pairwise fingerprints, and encrypts and decrypts an Opus frame with session-derived ratchets. This is the upstream C test, not a test of the Swift signaling wrapper. Its test sender identity is not a production SFU identity and this result does not establish live Discord interoperability.

The Swift package still has no media wrappers, and its signaling methods have not been exercised through this valid group. The upstream test does not establish tamper rejection, rekey, removal or reset behavior for PaneCord. Those remain necessary before integration; media ratchet inputs are borrowed by the published C API and owners must be retained. Failure, reset and epoch changes must invalidate media use, with no ordinary-call passthrough fallback.

Root repeated all nine tests against the replacement archive using OpenSSL 3.5.9 LTS and selected it for the standalone Swift package after its three tests passed. The legacy archive was not deleted. `PANECORD_DAVE_BUILD_DIR` can explicitly select another pinned build for reproduction. This does not validate the missing Swift media wrappers. No account, service, device, microphone or app was used in this reproduction.
