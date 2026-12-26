# PaneCord

PaneCord is a free, open-source Discord app for Mac. You can chat in servers, send direct messages, join voice calls and share your screen.

> [!WARNING]
> **Discord may block your account for using PaneCord.** This unofficial app [identifies itself as Discord Desktop](docs/client-identity.md). Discord does not endorse it. Read [Discord’s policy](https://discord.com/safety/platform-manipulation-policy-explainer-oct-2023) before signing in.
>
> The optional [FakeNitro plugin](docs/plugins.md) adds risk. It can send restricted emoji and stickers as links or uploads. This can violate Discord’s terms. It does not give you Nitro.

![PaneCord demo showing a channel, its messages and the member list](docs/screenshots/phase0-light.png)

*An earlier demo build with fictional people and messages.*

## Install the beta

You need an Apple Silicon Mac running macOS 26 or later and [Homebrew](https://brew.sh/). The command below will work only once the release and Homebrew tap are public.

```sh
brew install --cask mateuszjuszczyk/tap/panecord
```

Open PaneCord from Applications. If macOS blocks it, go to **System Settings → Privacy & Security**. Find PaneCord, click **Open Anyway** and confirm only if you trust the download.

The project signs releases with its own certificate. It does not pay for Apple Developer Program membership, so Apple has not notarized the app.

## Update

Quit PaneCord, then run these commands. The `--greedy` flag includes apps with a built-in updater.

```sh
brew update
brew upgrade --cask --greedy panecord
```

You can also use **Check for Updates…** in releases with updates enabled. The in-app installer requires the same signing certificate. If you are upgrading from 0.1.0, expect to sign in again for each account.

## Uninstall

To remove saved logins from Keychain, forget each account in PaneCord before quitting. Old 0.1.0 entries can remain. You can revoke old sessions in Discord.

Run `brew uninstall --cask panecord` to remove the app. To also move its settings, caches and local app data to the Trash, use this command instead. **It leaves Keychain logins intact.**

```sh
brew uninstall --cask --zap panecord
```

## What still needs testing

- Live Discord sign-in, messaging, notifications, calls, camera and screen sharing.
- Homebrew installation, first launch, upgrades and removal on a clean macOS 26 system.
- Updates between two real releases signed with the same certificate. We still need to check that both update methods preserve sign-in, launch approval and device permissions.

See the [release checklist](docs/releasing.md) for the full set of checks.

## Build from source

In addition to the Mac requirements above, install the following tools.

- Swift 6.2 or later (Xcode or Command Line Tools)
- Rust stable toolchain via [rustup](https://rustup.rs) (1.88+, Rust 2024 edition) with `rustfmt` and `clippy`
- Python 3.9+ for the license inventory, CMake and pkg-config for native dependencies

All commands run from the repository root.

### Build the `.app` bundle

```sh
./scripts/bundle-app.sh release build/release
open build/release/PaneCord.app
```

`scripts/bundle-app.sh [debug|release] [output-dir]` (defaults: `release` and `build`) builds the static Opus library and Rust core (`scripts/build-core.sh`), regenerates the UniFFI Swift bindings, compiles the app with `scripts/swiftw`, packages `PaneCord.app`, and applies a local ad-hoc code signature. To sign with an existing local certificate instead of ad-hoc signing, set `PANECORD_CODESIGN_IDENTITY`.

Use [the release checklist](docs/releasing.md) for signing, verification and source archives. Local ad hoc builds are for testing. The release configuration excludes the embedded web sign-in observer. QR sign-in and the native password form remain available. The session goes into Keychain and recent messages and drafts can remain on disk. Forgetting an account does not erase every local file.

The bundle version comes from `PANECORD_VERSION` (for example `PANECORD_VERSION=0.2.0 ./scripts/bundle-app.sh`; a leading `v` is dropped) or, when unset, from the git tag on `HEAD` or the latest tag before it (`0.0.0` if the repository has no tags). It never gets a `-dev` suffix: the update check sorts that before the tagged release and would offer the release you already have. `scripts/test-resolve-version.sh` tests the resolution.

`PANECORD_UPDATES_ENABLED` (`true` or `false`) sets `PaneCordUpdatesEnabled` in `Info.plist`. It defaults to `false` while the repository is private, because GitHub answers the app's unauthenticated release lookup with 404 and no token is ever embedded. Such builds make no update requests and say so under **Check for Updates…**. Once releases are public, build with `PANECORD_UPDATES_ENABLED=true`; the app reads the key at runtime and treats a missing key as enabled.

### Step-by-step build

```sh
./scripts/build-core.sh
./scripts/swiftw build --package-path app
./scripts/swiftw run --package-path app PaneCord
```

`scripts/swiftw` wraps `swift build|test|run` to handle SDK and Swift Testing macro-plugin paths on machines that have only the Command Line Tools installed (without full Xcode). Re-run `./scripts/build-core.sh` whenever Rust code exposed via `pc-ffi` changes.

### Mock mode (no account)

Run the UI against `MockDiscordClient` with no network traffic, no Keychain access, and no persisted appearance changes:

```sh
PANECORD_MOCK=1 build/release/PaneCord.app/Contents/MacOS/PaneCord
```

You can also pass `-PaneCordMock YES` to the app binary or run `PANECORD_MOCK=1 ./scripts/swiftw run --package-path app PaneCord`.

## Running tests

Before every push, run the local checks.

```sh
./scripts/ci-local.sh
```

It runs the Rust checks, builds the core and bindings, then builds and tests both Swift
packages, killing the app test step if it runs past 15 minutes (`APP_TEST_TIMEOUT` overrides).
Put its result (pass/fail and time) in the PR description.

To run pieces by hand:

Build the Rust core and generated Swift bindings once before running Swift tests:

```sh
./scripts/build-core.sh
./scripts/swiftw test --package-path app
./scripts/swiftw test --package-path app/PaneCordCore
```

Run Rust formatting, lint, and unit test checks:

```sh
(cd core && cargo fmt --check && cargo clippy --all-targets --all-features -- -D warnings && cargo test --all-features)
```

All default Swift and Rust test suites run offline using mock/fake transports and require no Discord account or token. See [`docs/development.md`](docs/development.md) for opt-in network checks and performance baseline tests.

## Project structure

```text
.
├── app/
│   ├── Package.swift                 # Swift 6.2 package (macOS 26+): PaneCord + PaneCordKit
│   ├── Icon/                         # AppIcon.icns and source .icon bundle
│   ├── PaneCordCore/                 # Swift package wrapping generated UniFFI bindings and libpc_ffi.a
│   ├── Sources/
│   │   ├── PaneCord/                 # App entry point, menus, settings scene, keyboard shortcuts window
│   │   └── PaneCordKit/              # UI features, DesignSystem, Models, Notifications, Services, Stores, Voice, Resources (en/pl/de)
│   └── Tests/PaneCordKitTests/       # Swift Testing unit and UI-model tests
├── core/
│   ├── Cargo.toml                    # Rust 2024 workspace (unsafe_code forbidden)
│   ├── crates/
│   │   ├── pc-account/               # Account, presence, folder, and DM order projections
│   │   ├── pc-auth/                  # QR remote auth and password/MFA login
│   │   ├── pc-cache/                 # Bounded SQLite offline cache
│   │   ├── pc-cli/                   # Developer protocol probe CLI
│   │   ├── pc-ffi/                   # UniFFI surface and Tokio runtime
│   │   ├── pc-gateway/               # Gateway WebSocket, zstd-stream, heartbeat, resume
│   │   ├── pc-http/                  # REST client and per-bucket/global rate limiting
│   │   ├── pc-identity/              # Client identity metadata
│   │   ├── pc-markdown/              # Bounded Discord markdown parser
│   │   ├── pc-model/                 # Protocol models and dispatch parsing
│   │   ├── pc-store/                 # Change stream and navigation state
│   │   ├── pc-transport/             # Transport traits, socket pump, and the Chromium transport
│   │   ├── pc-voice/                 # Voice/video session, RTCP/NACK, AEAD, DAVE integration
│   │   └── uniffi-bindgen/           # Swift binding generator
│   └── vendor/songbird/              # Vendored Songbird voice crate
├── native/
│   ├── PaneCordAudio/                # Native Opus Swift package
│   ├── PaneCordDave/                 # Native DAVE C/Swift wrapper package
│   └── DaveSupportedBuild/           # DAVE build support files
├── scripts/                          # Build, icon, Opus/DAVE, bundling, and Swift wrapper scripts
└── docs/                             # Architecture, development, feature specs, and icon assets
```

## Contributing

Contributions are welcome. Read [`CONTRIBUTING.md`](CONTRIBUTING.md) and [`docs/development.md`](docs/development.md) before opening a pull request, and run the Rust and Swift test suites locally. Never commit or share Discord tokens, passwords, Keychain data, or raw gateway/HTTP captures from a real account.

Additional documentation:

- [`docs/development.md`](docs/development.md) — toolchain setup, signing, testing, and troubleshooting
- [`docs/architecture.md`](docs/architecture.md) — crate responsibilities, UniFFI bridge, transport, and session lifecycle

## License

PaneCord is licensed under the [GNU General Public License v3.0](LICENSE). Third-party library notices are in [`THIRD_PARTY_VOICE_NOTICES.txt`](THIRD_PARTY_VOICE_NOTICES.txt) and [`THIRD_PARTY_TRANSPORT_NOTICES.txt`](THIRD_PARTY_TRANSPORT_NOTICES.txt).

Emoji artwork is [Twemoji](https://github.com/jdecked/twemoji) by Twitter, Inc. and other contributors, licensed under [CC-BY 4.0](https://creativecommons.org/licenses/by/4.0/). `scripts/build-twemoji-pack.py` builds `Twemoji.pack` from it.
