# PaneCord

A free, open-source, native Discord client for macOS, built with a Rust core and a SwiftUI/AppKit interface.

- **Rust core:** QR sign-in, gateway session, REST and rate limiting, exposed to Swift through UniFFI.
- **Native UI:** SwiftUI and AppKit on macOS 26+, following the system's light/dark appearance.
- **Free forever:** no paywall, no premium tier, no telemetry. GPL-3.0, so every fork stays open.

> **Status: early development.** PaneCord can sign in to a real account with a QR code and load your servers, channels, DMs and text messages. It is **not** a complete Discord client: voice, macOS notifications and full account settings are missing. Friends lists, explicit relationship actions, opening DMs, attachment sending and normal reaction add/remove are integrated but await live-account verification. CDN inline video/gifv is implemented with synthetic lifetime tests; native playback still needs manual verification. Basic account actions now include outgoing typing, pin/unpin, forwarding, full profile cards, group DMs, invite join/leave, member search and channel/member management primitives. Unavailable controls are disabled with help. See [`docs/status.md`](docs/status.md) for the exact state (in Polish).

## What works today

- **QR sign-in** approved in the official Discord app on your phone. No password or token is entered into PaneCord.
- The session is stored in the **macOS Keychain** and restored on the next launch.
- Real servers, channels (loaded when you open a server), DMs and paginated text history; new messages arrive live in the open channel.
- Sending, replying to, editing and deleting your own messages (covered by automated tests; not separately confirmed on a live account).
- Typing indicators, pin/unpin, message forwarding, full profile cards, group DM create/rename/leave, invite-based server join, leaving servers and member search (offline tests; live-account comparison pending).
- **Konto → Wyloguj się** removes the local session and attempts to end it on Discord's side.

**Integrated in the current build, awaiting live-account comparison:** server folders from account settings, DM ordering, presence/activity projections, CDN avatars and guild icons, plus native translucent Liquid Glass. Unknown presence stays unknown; missing images fall back to initials.

Search and pinned messages can open a bounded, read-only context around a known destination; returning to latest restores normal composition after a successful refresh. Unknown destinations and missing targets report errors, and forward context pagination is unavailable. See [message navigation](docs/message-jump.md). Conservative unread indicators use known latest and acknowledged IDs; missing data remains unknown. Automatic acknowledgement is limited to a visible newest row in the active key window; complete mention automations remain unimplemented. See [unread integration](docs/unread-integration.md).

Attachment sending is integrated through the native picker, bounded drafts and multipart transport, with exact retry payloads and a shared pending-file budget; live uploads remain unverified. See [attachment behavior and limits](docs/attachment-integration.md).

Message batches, bounded timeline retention, incremental table updates and media/emoji budgets are implemented with synthetic offline coverage; manual scrolling, accessibility and live-account checks remain pending. See [performance scope](docs/performance.md) and [the current plan](docs/next-steps.md). The B7 Swift channel adapter uses local gateway listings with REST fallback. A conservative Rust VIEW_CHANNEL permission engine is implemented; navigation hides only known Denied channels and keeps Unknown decisions conservative.

## Requirements

- Mac with Apple Silicon
- macOS 26 or later
- Swift 6.2 or later (Xcode, or the Command Line Tools)
- Rust stable via [rustup](https://rustup.rs) (recent toolchain, 1.88+)

## Build and run

```sh
./scripts/bundle-app.sh debug
open build/PaneCord.app
```

The script builds the Rust core, regenerates the Swift bindings, builds the app with `scripts/swiftw` and creates `build/PaneCord.app` with a **local ad-hoc signature**. Builds are not notarized or signed with a Developer ID; build from source on your own Mac.

Scan the QR code with Discord on your phone and confirm the login there. Never paste a Discord token into PaneCord, an issue, a log or an assistant.

Step-by-step builds, tests, the Command Line Tools workaround and troubleshooting are in [`docs/development.md`](docs/development.md).

## Documentation

| Document | Contents |
|---|---|
| [`docs/development.md`](docs/development.md) | Prerequisites, build, tests, CI, troubleshooting |
| [`docs/architecture.md`](docs/architecture.md) | How the code works today: crates, bridge, runtime, sign-in lifecycle |
| [`docs/status.md`](docs/status.md) | What works, what is in progress, what is missing (PL) |
| [`docs/basic-actions.md`](docs/basic-actions.md) | Typing, pins, forwarding, profiles, group DMs, invites, member search and management primitives |
| [`docs/offline-cache.md`](docs/offline-cache.md) | Bounded SQLite cache, cold start, retention and clearing |
| [`docs/emoji-stickers.md`](docs/emoji-stickers.md) | Server emoji and sticker picker, token insertion and sticker sending |
| [`docs/composer-autocomplete.md`](docs/composer-autocomplete.md) | `@` member and `#` channel autocomplete, ranking and keyboard rules |
| [`docs/mention-inbox.md`](docs/mention-inbox.md) | Toolbar mention inbox: candidacy, ordering, read state and backfill |
| [`docs/plan.md`](docs/plan.md) | Long-term plan and design decisions (PL) |
| [`docs/research.md`](docs/research.md) | Protocol and ecosystem research with sources (PL) |
| [`CONTRIBUTING.md`](CONTRIBUTING.md) | How to contribute |

## Disclaimer

PaneCord is not affiliated with or endorsed by Discord Inc. Third-party clients are against Discord's Terms of Service, and using one may put your account at risk. PaneCord currently identifies itself honestly as PaneCord rather than imitating the official client. Use it at your own risk.

## License

[GPL-3.0](LICENSE)
