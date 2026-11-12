# PaneCord core

The Rust workspace implements Discord protocol logic and exposes it to the native Swift app through UniFFI 0.32. See [`../docs/architecture.md`](../docs/architecture.md) for how the pieces fit together.

## Crates

- `pc-transport` — `Http` / `WsConnector` / `WsConn` traits and `GatewaySocket` (single reader into a bounded queue, single writer). The `native` feature adds reqwest + tokio-tungstenite transports, used by `pc-cli`.
- `pc-auth` — QR remote authentication (RSA-OAEP challenge, fingerprint check, ticket exchange).
- `pc-gateway` — gateway session: zstd-stream, heartbeat, resume, reconnect, close codes.
- `pc-http` — REST client with per-route, bucket and global rate limiting, cancellation and logout.
- `pc-model` — serde data types, snowflakes, partial updates, dispatch parsing.
- `pc-store` — `ChangeHub` (coalescing pull-based change stream) and `NavigationStore` (READY snapshot).
- `pc-account` — account projection (folders, DM order, presence, icons). Used by `pc-ffi` for account/user/member records and local guild channel projection.
- `pc-markdown` — placeholder for the Discord-markdown parser (empty).
- `pc-ffi` — UniFFI surface (`PaneClient`, `QrLogin`, records, errors) and the global Tokio runtime; built as a static library.
- `pc-cli` — debug probes: `version`, `http-get <url>`, `gateway-probe`, `auth-probe`.
- `uniffi-bindgen` — generates the Swift bindings, header and module map.

The B7 core/FFI channel foundation is committed at `8a63942`; [channel-ffi.md](../docs/channel-ffi.md) describes provenance and invalidations. Swift adapter and Rust permissions foundation work is in progress, not yet integrated into this baseline. Permission-filtered navigation remains future work.

## Build and test

From the repository root:

```sh
cd core
cargo fmt --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test --all-features
cd ..
./scripts/build-core.sh
./scripts/swiftw test --package-path app/PaneCordCore
```

`scripts/build-core.sh` builds `pc-ffi` in release mode and generates the Swift bindings, header and module map into `app/PaneCordCore`. The `PaneCordCore` Swift target uses Swift 5 language mode because generated UniFFI code is not yet Swift 6 clean. `scripts/swiftw` is needed on Command Line Tools-only machines; see [`../docs/development.md`](../docs/development.md).

## Bridge contract

- `PaneClient::new(config, http, ws)` takes Swift implementations of the foreign traits `HttpTransport` and `WsTransport`. `WsTransport::connect` returns a `WsConnectionHandle` wrapping a `WsConnection` with pull-based `receive()`, `send()` and idempotent `close()`.
- State changes are pulled, not pushed: Swift loops over `next_changes()` and receives coalesced `ChangeBatch { epoch, seq, changes }` until it returns `nil` after `shutdown`.
- Data crosses the bridge as records with `u64` IDs. Foreign callbacks may run on any thread, so Swift implementations must be `Sendable` and hop to `@MainActor` before touching UI state.
- UniFFI does not propagate async cancellation; use `cancel_requests()`, `QrLogin::cancel()` and `shutdown()` instead.
