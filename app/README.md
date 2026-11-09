# PaneCord app

From the repository root, run `./scripts/bundle-app.sh debug` to build Rust, regenerate the UniFFI bridge and create `build/PaneCord.app`. Open that app to sign in with a QR code approved in Discord on your phone. A session is saved in macOS Keychain; **Konto → Wyloguj się** removes it locally.

`Sources/PaneCord` contains the entry point; `Sources/PaneCordKit` contains the login/session controller, CoreDiscordClient adapter, state and views. MockDiscordClient remains available for deterministic UI tests, but the normal app starts with the real login flow.

Run `./scripts/swiftw test --package-path app` after `./scripts/build-core.sh`. Optional auth-free network checks run with `PANECORD_NETWORK_TESTS=1 ./scripts/swiftw test --package-path app/PaneCordCore`. They verify gateway HELLO and QR creation, without approving an account login.

See [implementation status](../docs/status.md) for limits and verification coverage.
