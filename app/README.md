# PaneCord app

Swift side of PaneCord. Two SwiftPM packages, both requiring macOS 26 and Swift 6.2+:

| Path | Contents |
|---|---|
| `Package.swift` | `PaneCordKit` (library) and `PaneCord` (executable) |
| `Sources/PaneCord` | App entry point: window, **Konto** and **Go** menus, switch between `LoginView` and `RootView` |
| `Sources/PaneCordKit/Stores` | `AppSession` (QR sign-in, restore, sign-out, change loop), `AppModel` (navigation state), `ChannelTimeline` (message window, optimistic sends) |
| `Sources/PaneCordKit/Services` | `DiscordClientService` protocol, `CoreDiscordClient` (real, over Rust), `MockDiscordClient` (deterministic test data), `SessionKeychain`, `MediaPipeline` (memory-only CDN images) |
| `Sources/PaneCordKit/Features` | Login, guild rail, channel sidebar, chat (`MessageListView` on `NSTableView`), member inspector, quick switcher, settings |
| `Sources/PaneCordKit/DesignSystem` | Theme, appearance and translucency (the Liquid Glass frontend is in progress) |
| `PaneCordCore/` | Generated UniFFI bindings, `PaneCordFFI` C module, `URLSessionHttpTransport` / `URLSessionWsTransport` and the static `libpc_ffi.a` |

Files under `PaneCordCore/lib`, `PaneCordCore/Sources/PaneCordFFI/include/*.h`, `module.modulemap` and `PaneCordCore/Sources/PaneCordCore/Generated` are produced by `scripts/build-core.sh` and are not committed. The generated static library and the app built by `scripts/bundle-app.sh` contain both `arm64` and `x86_64` slices.

## Build, run, test

From the repository root:

```sh
./scripts/bundle-app.sh debug                            # build everything, create build/PaneCord.app
open build/PaneCord.app

./scripts/build-core.sh                                  # needed before any Swift build or test
./scripts/swiftw test --package-path app/PaneCordCore
./scripts/swiftw test --package-path app
PANECORD_NETWORK_TESTS=1 ./scripts/swiftw test --package-path app/PaneCordCore   # opt-in, no account
```

Use `scripts/swiftw` instead of plain `swift` when only the Command Line Tools are installed; [`docs/development.md`](../docs/development.md) explains why.

The normal app always starts with the real QR sign-in. For UI work and screenshots, `build/PaneCord.app/Contents/MacOS/PaneCord -PaneCordMock YES` (or `PANECORD_MOCK=1`) runs on `MockDiscordClient` and never reads the Keychain or touches the network; `-PaneCordAppearance light|dark`, `-PaneCordDebugSearch "query"` and `-PaneCordDebugTooltip home|folder|guild-` preset the screen. `MockDiscordClient` is used by tests (and is `AppModel`'s default service); several controls that look functional only work with mock data. See [`docs/architecture.md`](../docs/architecture.md) for the session lifecycle.
