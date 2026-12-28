# Standalone native Opus

`native/PaneCordAudio` is an offline, owned Swift wrapper around the official
[libopus 1.6.1 release](https://downloads.xiph.org/releases/opus/opus-1.6.1.tar.gz).
The release tarball SHA-256 is
`6ffcb593207be92584df15b32466ed64bbec99109f007c82205f0194572411a1`.
Its BSD license, copyright and patent notice are retained in
[`OPUS-LICENSE.txt`](../native/PaneCordAudio/OPUS-LICENSE.txt); include those
notices when distributing the binary. The build fetches and verifies that exact
archive, builds universal static `arm64` + `x86_64` slices with `lipo` under
ignored `build/opus-native`, and does not install system packages. It needs
the macOS 26.5 command line SDK, make, curl and the Apple toolchain. Run from the repository root:

```sh
./scripts/build-opus.sh
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk ./scripts/swiftw test --package-path native/PaneCordAudio --scratch-path /tmp/panecord-audio-swift-build
```

Encoder input is exactly 960 frames per channel (1,920 interleaved finite
Float samples) at 48 kHz stereo; output is at most 1,275 bytes. Decoder input
is bounded to 61,202 bytes and must be nonempty; decoding allocates space for
5,760 frames **per channel** (120 ms), and returns interleaved stereo samples
for the packet's actual duration. These units and the maximum duration follow
[upstream opus.h](https://github.com/xiph/opus/blob/v1.6.1/include/opus.h).
The input limit is a conservative allocation bound, not a promise that every
packet of that size is valid; libopus validates its structure. Opus is lossy,
and truncated packets are not universally detectable: some byte prefixes are
independently valid packets. Empty packets are rejected rather than requesting
packet-loss concealment. Reset discards codec history. Each instance owns its
state and is intended for serial use; separate streams need separate instances.
No audio devices, packet transport, encryption, DAVE or live call is connected.

Root updated the implementation to the current stable 1.6.1 listed by the [official download page](https://opus-codec.org/downloads/), including its published SHA-256, before integration. Native device access, transport and DAVE integration remain absent.
