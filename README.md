# PaneCord

A free, open-source, native Discord client for macOS with a Liquid Glass interface.

- **Rust core**: gateway, REST, state, cache and (later) voice.
- **SwiftUI + AppKit UI**: native Liquid Glass on macOS 26+.
- **Free forever.** No paywall, no premium tier, no telemetry. Licensed under GPL-3.0 so every fork stays open.

> **Status:** early development. QR sign-in and authenticated text chat are under integration testing. This is not a complete Discord client. See [`docs/status.md`](docs/status.md).

## Build and sign in

Requires Apple Silicon, macOS 26+, Rust and Swift 6.2+ (Xcode or compatible Command Line Tools).

```sh
./scripts/bundle-app.sh debug
open build/PaneCord.app
```

Scan the QR code with Discord on your phone and confirm the login there. The account session is stored in this Mac's Keychain. Use **Konto → Wyloguj się** to remove the local session.

Voice, uploads, rich media, moderation and many other features remain unfinished. No account token needs to be pasted into the app or sent to an assistant.

> **Disclaimer:** PaneCord is not affiliated with or endorsed by Discord Inc. Third-party clients are against Discord's Terms of Service, and using one may put your account at risk. Use at your own risk.

## License

[GPL-3.0](LICENSE)
