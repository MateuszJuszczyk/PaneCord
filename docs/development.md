# Development

How to build, run and test PaneCord from a fresh checkout. For the code layout and data flow see [`architecture.md`](architecture.md); for contribution rules see [`../CONTRIBUTING.md`](../CONTRIBUTING.md).

## Prerequisites

| Requirement | Why |
|---|---|
| Mac with **Apple Silicon or Intel** | The core builds universal `arm64` and `x86_64` slices (`aarch64-apple-darwin` and `x86_64-apple-darwin`) on either host. |
| **macOS 26 or later** | Both Swift packages declare `.macOS(.v26)` and the app bundle sets `LSMinimumSystemVersion` 26.0. Liquid Glass APIs require it. |
| **Swift 6.2 or later** | `swift-tools-version: 6.2` in `app/Package.swift` and `app/PaneCordCore/Package.swift`. Either full **Xcode** or the **Command Line Tools** (CLT) is enough; there is no Xcode project, everything builds with SwiftPM. |
| **Rust (stable, via rustup)** with `rustfmt`, `clippy`, and both Apple targets | The workspace uses edition 2024 and let-chains, so use a recent stable toolchain (1.88 or newer). There is no `rust-toolchain` file; CI uses the latest stable. Install the targets with `rustup target add aarch64-apple-darwin x86_64-apple-darwin`. |

Install CMake and pkg-config for native dependencies and Python 3.9+ for bundle notices. Cargo fetches the locked Rust dependencies. The first build also downloads and verifies the pinned Opus archive. Both Swift packages use local dependencies.

## Build

All commands below run from the repository root.

### One step: app bundle

```sh
./scripts/bundle-app.sh debug      # or: release (default)
open build/PaneCord.app
```

`bundle-app.sh` runs `build-core.sh`, builds the `app` package for `arm64` and `x86_64` separately with `scripts/swiftw` (`--triple arm64-apple-macosx26.0` and `--triple x86_64-apple-macosx26.0`, because SwiftPM's multi-arch `--arch` option requires Xcode's xcbuild, which Command Line Tools-only machines lack), combines the two executables with `xcrun lipo -create`, writes `build/PaneCord.app` (`Info.plist`, bundle id `app.panecord.PaneCord`) and signs the finished universal bundle **ad hoc** (`codesign --force -s -`).

The version comes from `PANECORD_VERSION` (for example `PANECORD_VERSION=0.2.0`; a leading `v` is dropped) or, when unset, from the latest git tag. `PANECORD_UPDATES_ENABLED=true` turns on update checks, which are off by default in local builds.

### Step by step

```sh
./scripts/build-core.sh                          # Rust static lib + UniFFI bindings
./scripts/swiftw build --package-path app        # Swift app (PaneCordKit + PaneCord)
./scripts/swiftw run --package-path app PaneCord # optional: run the bare executable
```

`build-core.sh` sets `MACOSX_DEPLOYMENT_TARGET=26.0` (unless already set), builds `pc-ffi` with `cargo rustc --locked -p pc-ffi --release --target <triple> --lib --crate-type=staticlib` for `aarch64-apple-darwin` and `x86_64-apple-darwin`, runs the `uniffi-bindgen` crate once on the host slice, combines the two static libraries with `xcrun lipo -create` and copies the output into `app/PaneCordCore`:

- `lib/libpc_ffi.a` (universal `arm64` + `x86_64`)
- `Sources/PaneCordFFI/include/pc_ffiFFI.h` and `module.modulemap` (architecture-independent UniFFI output)
- `Sources/PaneCordCore/Generated/pc_ffi.swift` (module renamed to `PaneCordFFI`, architecture-independent)

These files are generated and git-ignored. **Re-run `build-core.sh` after every change to Rust code that the app links**, especially to the `pc-ffi` API, or Swift will build against stale bindings. The `PaneCordCore` target compiles in Swift 5 language mode because generated UniFFI code is not Swift 6 clean yet; the rest of the app uses Swift 6.

Running the bare executable through `swift run` can be handy for quick checks, but the bundle from `bundle-app.sh` (with its `Info.plist`, bundle identifier and signature) is the supported way to run the app.

### Why `scripts/swiftw`

`scripts/swiftw` is a thin wrapper around `swift build|test|run`. On a machine **with only the Command Line Tools** (no `/Applications/Xcode.app`) it:

1. sets `SDKROOT` to `MacOSX26.sdk` if that SDK is installed and `SDKROOT` is not already set. With the macOS 27 SDK from CLT, the SwiftUI macro plugin needed for `@State` and similar macros was missing, so SwiftUI code failed to compile;
2. for `test`, passes the Swift Testing macro plugin (`libTestingMacros.dylib`) to the compiler, because SwiftPM did not find it under CLT. `app/Package.swift` adds the same plugin path for its test target when the CLT directory exists.

With Xcode installed, `swiftw` passes everything straight through to `swift`. If you use CLT without `MacOSX26.sdk`, the wrapper cannot help; install an SDK that works or use Xcode. These workarounds reflect the toolchains seen on the maintainer's machine; re-check them when CLT or Xcode is updated.

### Signing and distribution

- By default, the bundle is signed **ad hoc** using codesign’s default designated requirement for local use only. It is **not** signed with a Developer ID and **not** notarized. A copy downloaded from elsewhere would be blocked by Gatekeeper; builds are meant to be produced locally from source.
- The Keychain item is tied to the app's code signature. Because every ad-hoc build has a new signature, macOS may ask for permission to access the stored session after a rebuild. Allowing it, or signing out and in again, resolves it. (Exact behaviour depends on the macOS version and has not been systematically tested.)
- To use an existing signing certificate, set `PANECORD_CODESIGN_IDENTITY` when running `scripts/bundle-app.sh`. The script does not create certificates or modify the Keychain. Do not restore the old identifier-only designated requirement to avoid rebuild prompts: unrelated binaries can claim that identifier.
- Legacy session migration uses a single in-place Keychain update. It pairs the schema marker with a fresh access object and includes the new token when saving a replacement. A failed migration keeps the prior entry intact. A memory fallback allows a retry and the app warns if persistence still fails. The marker records the schema and cannot independently verify an ACL.
- **macOS API semantics:** this is the file-based Keychain (no data-protection entitlement or `kSecUseDataProtectionKeychain`). `WhenUnlockedThisDeviceOnly` is supplied on creation but is not an enforced accessibility guarantee on this backend; the default app ACL is the relevant protection. See Apple's [TN3137](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains), [ACL overview](https://developer.apple.com/documentation/security/access-control-lists) and [return dictionary rules](https://developer.apple.com/documentation/security/item-return-result-keys). The macOS 26 SDK `Security/SecItem.h` also limits `kSecAttrAccessible` to synchronizable/data-protection items. Migration and prompts have only fake-backend coverage, not live Keychain validation.
- For a stable local identity, the user can create a **Code Signing** certificate in **Keychain Access → Certificate Assistant → Create a Certificate**, then run `PANECORD_CODESIGN_IDENTITY="<certificate name>" ./scripts/bundle-app.sh debug`. This is a manual user operation; agents must not create certificates or test certificate identities. Ad-hoc signing uses a cdhash requirement that changes on rebuild; a certificate identity can remain stable. The bundle script verifies the signature strictly, displays the designated requirement and rejects an identifier-only requirement.
- For distribution, see [Developer ID signing, notarization and ZIP export](releasing.md).

## Run and sign in

1. Open `build/PaneCord.app` and read the first-launch account warning before continuing.
2. Scan the QR code with the **official Discord mobile app** (already signed in) and approve the login on the phone.
3. After READY, the session is saved in the macOS Keychain and restored on the next launch without a QR code.
4. **Account → Sign Out** signs out: it removes the local session and attempts a remote logout.

The [native password form](native-sign-in.md) is an alternative to QR. The hosted login sheet is available only in debug builds. Do not paste tokens into the app, issues, logs or assistants. See [`architecture.md`](architecture.md#qr-sign-in-and-session-lifecycle) for the full lifecycle, including revocation and Keychain failures.

### Mock mode (no account)

```sh
build/PaneCord.app/Contents/MacOS/PaneCord -PaneCordMock YES -PaneCordAppearance dark
```

`-PaneCordMock YES` (or `PANECORD_MOCK=1`) runs the UI on `MockDiscordClient`: no Keychain access, no network, appearance changes are not saved. Useful for screenshots and UI work while a real session is open elsewhere. To run it next to a real PaneCord, copy the bundle and give the copy its own `CFBundleIdentifier` (then re-sign it ad hoc), so window state and preferences stay separate. DEBUG-only extra presets: `-PaneCordDebugSearch "query"` runs a message search after launch, `-PaneCordDebugTooltip home|folder|guild-` shows a guild rail label.

## Tests and checks

`./scripts/ci-local.sh` runs everything below in CI order, with timeouts, and is the
check to run before every push. GitHub Actions runs only when started by hand.

### Rust (same as CI)

```sh
cd core
cargo fmt --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test --all-features
```

Rust tests use fake transports and scripted gateway frames; they do not touch the network.

### Swift

Run `./scripts/build-core.sh` first, so the bindings and static library exist.

```sh
./scripts/swiftw test --package-path app/PaneCordCore   # bridge + URLSession transport tests
./scripts/swiftw test --package-path app                # PaneCordKit: timeline, navigation races, session flow
```

The `app` tests use `MockDiscordClient`, and the session tests drive a real `PaneClient` over fake HTTP/WebSocket transports (restore → account → guild → channel → history → sign-out, Keychain save failure, revocation, offline restore). They use in-memory credential stores and an injected dictionary Keychain backend (legacy/current entries, failed add/update/delete, retry and removal) and **do not touch your Keychain**.

### Synthetic performance and cache regressions

`./scripts/performance-baseline.sh` opts into the 10,000-message offline test-process workload; [performance.md](performance.md) records its historical runs and limits. It does not launch the app, measure app RAM or demonstrate 120 Hz. Ordinary tests leave its expensive body disabled. In shared checkouts, use a separate scratch directory, for example:

```sh
./scripts/swiftw test --package-path app --scratch-path /tmp/panecord-doc-example-build --filter 'TimelineRetentionTests|MediaPrivacyTests|MediaBudgetTests|MediaDiskConcurrencyTests|EmojiCacheTests'
```

These suites use synthetic data, injected loaders and uniquely owned temporary directories. Media disk cleanup is asynchronous: tests await the internal disk barrier before checking deletion; lifecycle return only means logical invalidation. See [retention](timeline-retention.md), [budgets](media-budget.md), [disk ordering](media-disk-io.md) and [emoji cache](emoji-cache.md). No live-cache inspection is required. This command is a reproduction example, not a claim that it was rerun for documentation edits.

### Opt-in network checks

Two tests in `PaneCordCore` talk to Discord without any account or token. They are skipped unless explicitly enabled:

```sh
PANECORD_NETWORK_TESTS=1 ./scripts/swiftw test --package-path app/PaneCordCore
```

They check that a gateway HELLO arrives through URLSession → UniFFI → Rust (with zstd-stream) and that remote auth produces a QR URL. They never approve a login.

The debug CLI offers similar probes using Rust's native transport (reqwest / tokio-tungstenite, not URLSession):

```sh
cd core
cargo run -p pc-cli -- gateway-probe
cargo run -p pc-cli -- auth-probe     # stops after the QR stage, nothing to scan
cargo run -p pc-cli -- version
```

Live-account behaviour (QR approval, real servers and messages) is verified manually; there is no automated test against a real account, and none should be added that requires credentials.

### CI

`.github/workflows/ci.yml` runs on `macos-26` for pushes to `main`, pull requests and manual dispatch when the repository is public, and calls `scripts/ci-local.sh`. It installs both Rust targets and builds a universal `arm64` + `x86_64` app bundle with `bundle-app.sh`, then verifies both slices. `ci-local.sh` runs:

- **core:** `cargo fmt --check`, Clippy with `-D warnings`, `cargo test --all-features`, `build-core.sh`, then `swiftw build` and `swiftw test` in `app/PaneCordCore`;
- **app:** `build-core.sh`, then `swiftw build` and `swiftw test` with `--package-path app`;
- **bundle:** `bundle-app.sh debug` into a scratch directory and `lipo -verify_arch` for both `arm64` and `x86_64`.

Network tests are not enabled in CI.

## Logs and diagnostics

- Rust exposes `init_logging(dir)` (daily rolling `panecord.log` via `tracing`), but the app does not call it yet, so no log file is produced.
- `pc-gateway` and `pc-http` are written not to log tokens or full payloads. Keep it that way.
- Never attach raw gateway captures, HAR files, Keychain exports or screenshots showing tokens or private messages to issues or PRs.

## Troubleshooting

| Symptom | Likely cause |
|---|---|
| `no such module 'PaneCordFFI'`, missing `pc_ffiFFI.h`, or linker cannot find `pc_ffi` | `build-core.sh` has not run, or failed. |
| Swift errors about missing or changed `PaneClient` methods | Stale generated bindings: re-run `build-core.sh`. |
| `@State` / SwiftUI macro plugin errors with CLT | Not using `scripts/swiftw`, or `MacOSX26.sdk` is not installed. |
| `plugin for module 'TestingMacros' not found` | Run tests through `scripts/swiftw test`. |
| QR expires or shows "Discord wymaga dodatkowej weryfikacji" | Codes expire after the server's timeout; CAPTCHA is not supported in-app. Retry, or open the official app first. |
