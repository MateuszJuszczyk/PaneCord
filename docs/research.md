# PaneCord: research

As of 2026-11-09. Sources are given with each section. **[?]** marks things that are unverified and should be checked before implementation.

---

## 1. Existing open-source clients

| Client | Stack | Status | License | Voice | What we learn from it |
|---|---|---|---|---|---|
| [Swiftcord](https://github.com/SwiftcordApp/Swiftcord) | pure SwiftUI, macOS 26+, Apple Silicon | `main` (legacy) is archived. The `v2` branch has only a README and a page, **the v2 sources are not public**. Issue [#198](https://github.com/SwiftcordApp/Swiftcord/issues/198): "3 years of silence" | none on v2 | not stated | Competitor no. 1. Has multi-account, pop-out windows and a global shortcut. It claims 225 MB of RAM on an M3 Pro (official client: 842 MB), so that is the minimum we have to beat. Most common bugs: endless loading after login (#182, #167) |
| [Accord](https://github.com/tealbathingsuit/accord) | Swift/SwiftUI, macOS 11+ | unmaintained | BSD-4 | not stated | Feature scope, Homebrew cask. The lack of auto-update is a minus |
| [Abaddon](https://github.com/uowuo/abaddon) | C++ / GTK3, SQLite | sporadic | GPL-3.0 | **yes, with DAVE (libdave + mlspp)** | **The main reference for voice and DAVE.** Has remote auth (QR), a disk cache (SQLite), a cap on parallel image downloads (20) and prefetch. Identifies itself as a web client |
| [discordo](https://github.com/ayn2op/discordo) | Go TUI | active | GPL-3.0 | yes | Login: password, QR or token. **Impersonates a browser TLS fingerprint by default.** Keyring bugs (#644, #417) |
| [Dorion](https://github.com/SpikeHD/Dorion) | Tauri (web app wrapper) | active | GPL-3.0 | yes (via web) | Does not implement the protocol. Shows what users expect: themes, plugins, push-to-talk, Rich Presence |
| [Vesktop](https://github.com/Vencord/Vesktop) | Electron | active | GPL-3.0 | yes | On macOS the most frequently reported problems concern screen share and stream audio (#1394, #1377) |
| [Legcord](https://github.com/Legcord/Legcord) | Electron | **End of Life** | OSL-3.0 | via web | The README claims "Discord is moving the client to Rust" **[?]** |

**Native clients in Rust** ([topic](https://github.com/topics/discord-client?l=rust)): almost all are young and have a few stars each. `chojs23/concord` (TUI, 1.7k★), `yapfast` (Slint, voice, ~30 MB RAM) and `Ak4ai/Litecord` (Slint, `dave-e2ee`) stand out. None is mature. **[?]** Licenses not checked.

### Conclusions
1. **There is no good, open, native macOS client.** Accord is abandoned and the Swiftcord v2 sources are closed. That gap is our opportunity.
2. Electron and Tauri wrappers give nothing to copy on the protocol side. Only Abaddon and discordo have real implementations, and both are GPL-3.0, so they are licence-compatible with us.
3. Recurring mistakes in others, that is, what we must avoid:
   - hanging at login or while loading READY,
   - image loading and caching,
   - token storage (keyring),
   - incomplete `X-Super-Properties` (leads to anti-spam flags),
   - on macOS, screen share and stream audio.

---

## 2. Discord user API

Main source: [docs.discord.food](https://docs.discord.food), the unofficial user API documentation (Userdoccers).

### Gateway
- URL: `wss://gateway.discord.gg/?v=9&encoding=json&compress=zstd-stream`. API v9 is the default for clients. With zstd-stream one decompression context serves the whole connection.
- **IDENTIFY (op 2):** `token`, `properties` (Client Properties), `capabilities` (bitfield), `presence`, `client_state` (cache versions: `guild_versions`, `read_state_version`, `user_guild_settings_version`…). Intents: a user account has all of them by default, but `MESSAGE_CONTENT` has to be enabled explicitly.
- **Capabilities** ([table](https://docs.discord.food/gateway/using-gateway#gateway-capabilities)): the ones that matter to us are `VERSIONED_READ_STATES`, `VERSIONED_USER_GUILD_SETTINGS`, `DEDUPE_USER_OBJECTS`, `PRIORITIZED_READY_PAYLOAD`, `AUTH_TOKEN_REFRESH`, `USER_SETTINGS_PROTO`, `CLIENT_STATE_V2` and `PASSIVE_GUILD_UPDATE(_V2)`. We do not copy the sample value from the documentation (`1734653`) blindly, because it has bits outside the table.
- **READY + READY_SUPPLEMENTAL:** with `PRIORITIZED_READY_PAYLOAD` the first READY is light, and members, presence and voice states arrive in the supplemental. This makes the UI show up faster.
- **Resume:** op 6 to `resume_gateway_url`. Closing the socket with code 1000 or 1001 ends the session (the user goes offline), so we use a different code on reconnect.
- **Heartbeat:** the first one with random jitter, then every `heartbeat_interval`. Op 1 or op 40 (QoS). A missing ACK means reconnect and resume.
- **Limits:** 120 events per 60 s per connection. Presence: 5 per 20 s.

### Lazy loading
- Guild subscriptions happen when the user opens a channel. Threads sync only after a subscription.
- Op 8 Request Guild Members: max 100 results for a prefix query. Only people with moderation permissions get the full list.
- **[?] To read up on:** op 37 "Guild Subscriptions Bulk" and `GUILD_MEMBER_LIST_UPDATE` (the member list in the right panel). This is key for the member list.

### Read states and unread ([read-state](https://docs.discord.food/topics/read-state))
- Versioned `read_state` in READY: `last_acked_id`, `mention_count`, `badge_count`, `last_pin_timestamp`, `flags`.
- **Mention counts are computed by the client** on MESSAGE_CREATE. The server does not do it, so this is logic for the core.
- Ack: `POST /channels/{id}/messages/{id}/ack` (with a `token` that has to be sent back) and `POST /read-states/ack-bulk`.
- **[?]** `user_guild_settings` (mutes, notifications): to read up on in `/resources/user-settings`.

### Login ([authentication](https://docs.discord.food/authentication))
- `POST /auth/login` returns a `token` or `mfa: true` + a `ticket` and the available methods (`totp`, `sms`, `backup`, `webauthn`).
- `POST /auth/mfa/{type}` returns a `token`.
- Logging in from a new location requires verification by email (`/auth/authorize-ip`) or by phone (error 70007).
- We send `X-Fingerprint` before logging in.
- **[?] To read up on:** captcha (hCaptcha, `captcha_key`, `captcha_rqtoken`) and QR remote auth. Abaddon and discordo have QR, so they are a good reference.

### Headers and rate limits
- `Authorization: <token>` (no prefix), `User-Agent` consistent with `browser_user_agent`, **`X-Super-Properties`** (base64 JSON of Client Properties; important for anti-spam systems), `X-Discord-Locale`, `X-Discord-Timezone` **[?]**.
- 429 returns `retry_after` (float). `X-RateLimit-Scope: shared` does not count toward a ban. Global limit: 50 req/s.
- **A 24 h IP ban** for more than 10,000 invalid responses (401/403/429) within 10 minutes. The rate limiter has to be flawless.
- 403 with code `40333` means a Cloudflare block (a bad request or User-Agent).

### Messages
- Message types: 0 DEFAULT, 19 REPLY, 21 THREAD_STARTER, 46 POLL_RESULT and others. Flags: `SUPPRESS_EMBEDS`, `IS_VOICE_MESSAGE`, `HAS_SNAPSHOT` (forward), `IS_COMPONENTS_V2`.
- Forwards work through `message_reference.type = 1` + `message_snapshots`. Abaddon has a bug here (#402).
- Polls: `poll` + `MESSAGE_POLL_VOTE_ADD/REMOVE` events.
- **[?] Attachment upload** (cloud upload: `POST /channels/{id}/attachments`, then PUT, then the message): to be confirmed in `/topics/cloud-uploads`.

### Account risk
The documentation explicitly warns that suspicious sessions may be blocked. Abaddon and Legcord confirm that third-party clients can trigger the anti-spam filter. Mitigations are described in `plan.md`, the "Account security" section.

---

## 3. Voice, video, DAVE

Sources: [voice-connections](https://docs.discord.food/topics/voice-connections), [daveprotocol.com](https://daveprotocol.com), [libdave](https://github.com/discord/libdave).

- **Flow:** gateway op 4, then `VOICE_STATE_UPDATE` + `VOICE_SERVER_UPDATE`, then voice WS (v8/v9): Identify (with `max_dave_protocol_version`), Hello, Ready (`ssrc`, `ip`, `port`, `modes`). Then UDP IP discovery, Select Protocol, Session Description (`secret_key`, `dave_protocol_version`) and Speaking.
- **Transport encryption:** `aead_aes256_gcm_rtpsize` (preferred) and `aead_xchacha20_poly1305_rtpsize` (**required**). All `xsalsa20_*` modes have been dead since 2024-11-18.
- **DAVE (E2EE) is mandatory from 1 March 2026** for DMs, groups, voice channels and streams (except stage). A client without DAVE gets close code **4017**. So there is no voice without DAVE.
  - DAVE is based on MLS (RFC 9420) with ciphersuite 2 (P-256, AES128-GCM, SHA256). Keys are per sender. Opcodes 21–31, binary part.
  - **libdave**: C++ under the MIT licence, depends on mlspp and OpenSSL/BoringSSL. **[?]** No C API or Rust bindings found. Abaddon links libdave directly.
- **Video and screen share:** codecs AV1, H265, H264 (default), VP8, VP9, with simulcast (`streams`, op 12, op 15). Go Live is a **separate** RTC connection with its own WS and SSRC. Per-codec packetization is not documented.
- **[?] Rust:** `songbird` (voice, serenity ecosystem) and DAVE crates for Rust (e.g. `davey`, `dave-e2ee` from Litecord) need to be checked. They may save writing C++ FFI.

---

## 4. Liquid Glass (macOS 26 / 27)

Sources: WWDC25 [219](https://developer.apple.com/videos/play/wwdc2025/219/), [256](https://developer.apple.com/videos/play/wwdc2025/256/), [310](https://developer.apple.com/videos/play/wwdc2025/310/), [356](https://developer.apple.com/videos/play/wwdc2025/356/); WWDC26 [102](https://developer.apple.com/videos/play/wwdc2026/102/), [269](https://developer.apple.com/videos/play/wwdc2026/269/), [272](https://developer.apple.com/videos/play/wwdc2026/272/), [289](https://developer.apple.com/videos/play/wwdc2026/289/), [321](https://developer.apple.com/videos/play/wwdc2026/321/).

**HIG rules that bind us directly:**
- Glass is **only in the navigation and controls layer**, never in content. Messages and embeds are not glass.
- We do not put glass on glass. We do not mix the `.regular` and `.clear` variants. `.clear` only over rich media.
- We tint only primary actions.

**API:**
- SwiftUI: `.glassEffect()`, `Glass.regular/.clear/.interactive()/.tint()`, `GlassEffectContainer`, `glassEffectID`/`glassEffectUnion` (morphing), `.buttonStyle(.glass/.glassProminent)`, `backgroundExtensionEffect()`, `scrollEdgeEffectStyle`. We check the exact signatures in Xcode 27.
- AppKit: `NSGlassEffectView` (with `contentView`), `NSGlassEffectContainerView`, `NSSplitViewController` (the sidebar gets glass automatically), `NSBackgroundExtensionView`, `NSSplitViewItemAccessoryViewController`. On macOS 27, additionally `cornerConfiguration` / `.containerConcentric`.
- **New in macOS 27:** the user has a slider from "ultra clear" to "fully tinted". Sidebars reach the window edge. A "bounce" effect on click. All windows share one corner radius. When building with Xcode 27 it is not possible to turn Liquid Glass off.
- **macOS 27 runs only on Apple Silicon.** Tahoe 26 is the last system for Intel. **[?]** Time-dependent information, not verified here against an Apple source; do not treat as fact.
- Accessibility: Reduce Transparency, Increase Contrast, Reduce Motion and "show borders" are handled by the system itself. Custom controls have to respect them.

**Message list:** in SwiftUI, `List` on macOS is 6–16× faster than before (WWDC25). `LazyVStack`, however, estimates heights, which breaks scroll anchoring when history is loaded from the top and for rows that change height. In a chat this happens constantly. **Decision: `NSCollectionView` with a diffable data source.** We prototype and profile.

**SwiftUI + AppKit hybrid (WWDC26 272):** `NSHostingView`, `NSHostingMenu`, `@Observable` also drives AppKit views (by default in the 2026 releases).

---

## 5. Rust ↔ Swift bridge: UniFFI

Sources: [docs](https://mozilla.github.io/uniffi-rs/latest/), [CHANGELOG](https://github.com/mozilla/uniffi-rs/blob/main/CHANGELOG.md).

- Version **0.32.2** (2026-09-22). Proc-macro mode (`uniffi::setup_scaffolding!()`, `#[uniffi::export]`). Bindings are generated by `uniffi-bindgen-swift --xcframework --modulemap` in library mode.
- `async fn` maps to Swift `async`. `async_runtime = "tokio"`. **No cancellation**, so we implement cancellation ourselves (a token or `cancel()`).
- Events from Rust to Swift go through **foreign traits** (`#[uniffi::export(foreign)]`); callback interfaces are "soft deprecated". Callbacks arrive from any thread, so in Swift we hop to `@MainActor`. Methods must return `Result`.
- Swift 6: the generated code is mostly `Sendable`, and foreign trait implementations also have to be `Sendable`. Known gaps are in async code.
- Pitfalls:
  - the bindings and the crate must be the same version (checksums),
  - reference cycles between Rust and Swift leak,
  - the modulemap in the XCFramework must be named `module.modulemap`.
- `cargo-swift` makes packaging easier, but it does not support 0.32 yet **[?]**. Plan B: our own script (`cargo build` + `uniffi-bindgen-swift` + `xcodebuild -create-xcframework`).
- Alternative: `swift-bridge` (async both ways). We stay with UniFFI because it has a bigger ecosystem and Mozilla uses it.

---

## 6. Rust: libraries

- `twilight` and `serenity` are bot-oriented. **`twilight-model` can be used on its own**, so we are considering reusing some of its types. The user API, however, has many fields that bots do not (READY, read states, settings proto). Decision: **our own models**, with `twilight-model` as inspiration.
- Candidates:
  - `tokio`,
  - `tokio-tungstenite` (WS),
  - `zstd` (zstd-stream),
  - `serde` + `simd-json`/`sonic-rs` (parsing),
  - `reqwest`/`hyper` (HTTP, only as a fallback, see the plan),
  - `rusqlite` (cache),
  - `opus` (voice),
  - `prost` (user settings proto).

---

## 7. Open questions to read up on before the relevant phases

1. `GUILD_MEMBER_LIST_UPDATE` and op 37: the member list (phase 3).
2. Captcha (hCaptcha) and QR remote auth (phase 1). *Update 2026-11-09: QR remote auth is implemented and works on a real account; CAPTCHA is still open.*
3. Cloud upload of attachments (phase 4).
4. `user_guild_settings` and notifications (phase 4).
5. Gateway close codes: which ones allow resume (phase 1).
6. `X-Discord-Timezone` and the full set of Client Properties for the Safari web client (phase 1).
7. Rust DAVE (`davey`, `dave-e2ee`) and `songbird`: status and licences (v1.0 voice).
8. Legcord's claim "Discord is moving to Rust": does it change anything in the protocol?
9. Whether the TLS fingerprint from `URLSession` is consistent with the claimed Safari web client (see the plan, decision D4).
