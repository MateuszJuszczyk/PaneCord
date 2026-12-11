<p align="center">
  <img src="docs/icon.png" width="128" alt="PaneCord icon">
</p>

<h1 align="center">PaneCord</h1>

<p align="center">
  A free, open-source native macOS Discord client built with SwiftUI, AppKit, and a Rust protocol core.
</p>

---

PaneCord pairs a native SwiftUI/AppKit interface for macOS 26+ with a Rust core (`pc-ffi`) bridged through UniFFI. Swift owns macOS Keychain storage, media capture, and the UI; Rust owns Discord networking (a Chromium TLS transport for Discord hosts), protocol logic, rate limiting, gateway state, voice transport, and local caching. There is no paywall and no telemetry.

> **Account risk**
>
> PaneCord is an unofficial client that presents itself as Discord Desktop. Discord may restrict or suspend an account used with PaneCord. Review the [client identity](docs/client-identity.md) and [Discord policy](https://discord.com/safety/platform-manipulation-policy-explainer-oct-2023) before signing in. The first launch asks for confirmation before starting or restoring a session.

## Features

- **Authentication & sessions:** QR remote sign-in approved in the official Discord mobile app, email/password sign-in with MFA and SMS verification, macOS Keychain session persistence, up to five switchable accounts, account security settings, and active session management.
- **Chat & messaging:** Servers with folder grouping, text and announcement channels (including announcement following and age-restricted gates), paginated history backed by a bounded SQLite cache, replies, editing, deleting, bulk delete, message forwarding, pinned messages, reactions and reaction user lists, polls, slash commands with interactive components and modal forms, inline Discord markdown (code blocks, spoilers, live timestamps), file attachment staging and uploads, voice message playback, custom/Unicode emoji and sticker pickers, GIF search and favorite GIFs, `@` member and `#` channel autocomplete, typing indicators, and text-to-speech.
- **Forums & threads:** Active and archived thread lists, thread creation and administration, and forum channels with tag filtering and tag management.
- **Direct messages, friends & profiles:** Direct messages, group DM creation and recipient management, friends list and relationship actions, message requests, and user profile cards with mutuals, profile frames/effects, connected accounts, and rich activity/presence.
- **Voice, video & screen share:** Voice channels, DM calls, and Stage channels with native Opus audio, DAVE end-to-end voice encryption, camera video capture and playback, screen sharing with system audio, push-to-talk, audio device selection and microphone test, per-user audio controls, soundboard, and voice channel statuses.
- **Navigation, search & notifications:** Quick Switcher, message search with jump-to-context, toolbar mention inbox, unread indicators, customizable keyboard shortcuts, `panecord://` and `discord://` deep links, native macOS notifications, and dock badge controls.
- **Moderation & server administration:** Member list, roles and role members, bans, AutoMod rules, audit log, member pruning, invites, webhooks, custom emoji/sticker/soundboard management, scheduled events, server settings, widgets, templates, welcome screen, membership screening, onboarding, join requests, and server discovery.
- **Desktop integration:** A downloads window, pasting images into the composer, an optional menu bar item, HTTP/SOCKS proxy support, cache controls, and update notifications from GitHub releases.
- **Appearance & localization:** System, Light, and Dark modes; macOS Liquid Glass or opaque window backgrounds; monochrome or custom accent colors; Compact, Cozy, and Roomy message density; community themes gallery; and 15 interface languages, including English, Polish and German.

## Requirements

- Mac with Apple Silicon (`aarch64-apple-darwin`)
- macOS 26.0 or later
- Swift 6.2 or later (Xcode or Command Line Tools)
- Rust stable toolchain via [rustup](https://rustup.rs) (1.88+, Rust 2024 edition) with `rustfmt` and `clippy`
- Python 3.9+ for the license inventory, CMake and pkg-config for native dependencies

## Building and running

All commands run from the repository root.

### Build the `.app` bundle

```sh
./scripts/bundle-app.sh release build/release
open build/release/PaneCord.app
```

`scripts/bundle-app.sh [debug|release] [output-dir]` (defaults: `release` and `build`) builds the static Opus library and Rust core (`scripts/build-core.sh`), regenerates the UniFFI Swift bindings, compiles the app with `scripts/swiftw`, packages `PaneCord.app`, and applies a local ad-hoc code signature. To sign with an existing local certificate instead of ad-hoc signing, set `PANECORD_CODESIGN_IDENTITY`.

Use [the release checklist](docs/releasing.md) for signing, notarization, verification and source archives. Local ad hoc builds are for testing. The release configuration excludes the embedded web sign-in observer. QR sign-in and the native password form remain available. The session goes into Keychain and recent messages and drafts can remain on disk. Forgetting an account does not erase every local file.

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

CI runs locally, not on GitHub Actions (the workflow is manual-only because macOS runner
minutes are billed 10x). Before every push, run the same checks CI ran:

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
- [`docs/status.md`](docs/status.md) — detailed feature status (Polish)

## Disclaimer

PaneCord is an unofficial third-party client and is not affiliated with, endorsed by, or supported by Discord Inc. Using third-party clients may violate Discord's Terms of Service and could put your account at risk. PaneCord presents itself to Discord as the official desktop client rather than as PaneCord (see [`docs/client-identity.md`](docs/client-identity.md)). This is not a safety measure: Discord can still restrict or ban the account, and none of it has been verified against the live service. Use at your own risk.

## License

PaneCord is licensed under the [GNU General Public License v3.0](LICENSE). Third-party library notices are in [`THIRD_PARTY_VOICE_NOTICES.txt`](THIRD_PARTY_VOICE_NOTICES.txt) and [`THIRD_PARTY_TRANSPORT_NOTICES.txt`](THIRD_PARTY_TRANSPORT_NOTICES.txt).

Emoji artwork is [Twemoji](https://github.com/jdecked/twemoji) by Twitter, Inc. and other contributors, licensed under [CC-BY 4.0](https://creativecommons.org/licenses/by/4.0/). `scripts/build-twemoji-pack.py` builds `Twemoji.pack` from it.
