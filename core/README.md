# PaneCord core

The Rust workspace owns client state and exposes it to the native Swift app through UniFFI.

## Crates

- `pc-model` — shared Discord data types, snowflakes and permissions.
- `pc-transport` — transport abstractions (being added).
- `pc-http` — HTTP endpoints, rate limiting and retries.
- `pc-gateway` — gateway WebSocket, heartbeat, resume and dispatch.
- `pc-store` — in-memory state and SQLite cache.
- `pc-markdown` — Discord Markdown parser and AST.
- `pc-ffi` — UniFFI bridge and client API.
- `pc-cli` — debugging and event replay CLI.
- `uniffi-bindgen` — generates Swift bindings and headers.

## Build and test

From the repository root:

```sh
cd core
cargo fmt --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test --all-features
cd ..
./scripts/build-core.sh
(cd app/PaneCordCore && ../../scripts/swiftw build && ../../scripts/swiftw test)
```

`scripts/build-core.sh` builds the Rust static library and generates the Swift bindings, headers and module map into `app/PaneCordCore`. The package's `PaneCordCore` target uses Swift 5 language mode because generated UniFFI code is not yet Swift 6 clean.

On Command Line Tools-only machines, `scripts/swiftw` selects the macOS 26 SDK because the macOS 27 SDK's SwiftUI macro plugin is missing from CLT; for tests it explicitly loads the Swift Testing macro plugin. With Xcode installed it passes through to Swift.

## Bridge contract

`PaneClient` exposes the core API and accepts an `EventSink`, `HttpTransport` and `WsTransport`. Swift supplies these foreign implementations. `WsTransport` returns a `WsConnection` wrapped in a `WsConnectionHandle`; `WsListener` delivers WebSocket events back to Rust.

Foreign callbacks may arrive on any thread. Swift implementations must be `Sendable` and hop to `@MainActor` before touching UI state. UniFFI has no async cancellation propagation, so cancellable operations require explicit cancel methods.
