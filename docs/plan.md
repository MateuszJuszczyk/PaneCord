# PaneCord: build plan

The plan describes the order of work without dates. Each phase ends in a working, testable state. Protocol details and sources are in [`research.md`](research.md).

> **How to read this plan.** This is the **target** plan and a history of decisions, not a description of what works. The actual state of the code is described by [`status.md`](status.md) and [`architecture.md`](architecture.md) (EN). The **Status (2026-11-09)** annotations on decisions and phases say how far a given item has been realised. Where the plan and the code differ, `architecture.md` describes the code, and the plan remains the intent unless an annotation says the decision was changed.

**B5 (2026-11-12):** locally implemented the URL policy (H10), media cache privacy (M12), text/attachment/component spoilers with lazy reveal (M15) and disabling dead controls (M17). Details, tests and parser limitations: `status.md` / `architecture.md`. B5 remains partial: L04 (inserting Shift/Option-Return at the cursor position of an active edit) and manual checks of light/dark, VoiceOver and Full Keyboard Access are still open; no live account.

### Phase status at a glance (2026-11-09)

| Phase | Status |
|---|---|
| 0: foundation | Done with deviations: SwiftPM instead of an Xcode project, a static library instead of an XCFramework, no `CONTRIBUTING.md` in phase 0 (added later). A UI skeleton on mocks exists. |
| 1: login and connection | Partial: QR remote auth, session in the keychain, gateway (zstd, heartbeat, resume, reconnect), REST with a rate limiter, READY → navigation snapshot. Missing: password/MFA/CAPTCHA, READY_SUPPLEMENTAL in the app, SQLite, `client_state`, capabilities, fixtures and replay in `pc-cli`. |
| 2: navigation | Started: real servers, channels and DMs, categories, ⌘K. Folders, DM order, presence and icons are integrated (`pc-account`, `MediaPipeline`); account updates reach the UI. Missing: permissions, unread, mutes. |
| 3: messages | Started: text history, new messages from the gateway, sending text with a nonce, a list on `NSTableView`. Missing: markdown in Rust, embeds, attachments, reactions, editing, deleting, read states, member list. |
| 4, 5, v1.0, v1.x | Not started (apart from the light/dark/system appearance from phase 5). |

---

## Product goals

1. **A complete text client already in the MVP.** Everything used day to day, apart from voice and video.
2. **Native Liquid Glass** compliant with the HIG: glass in navigation, clean content.
3. **Better performance than Swiftcord:** < 225 MB RAM on a large account and a fast start from cache.
4. **Free and open forever:** GPL-3.0, no telemetry, no paywall.

Outside the MVP: voice (v1.0), video and screen share (v1.x), extended themes and plugins (later).

---

## Key decisions

| # | Decision | Rationale | Status (2026-11-09) |
|---|---|---|---|
| D1 | **Rust core + SwiftUI/AppKit UI**, bridge through **UniFFI 0.32** (proc-macro) | A fast, portable core and 100% native glass | Done |
| D2 | **macOS 26+, Apple Silicon only** | Liquid Glass requires 26. A simpler build (one `aarch64-apple-darwin` target). The claim "macOS 27 does not support Intel anyway" comes from the research and is **unverified [?]**; it is not needed to justify the decision | Done (minimum 26.0 in the packages and the bundle) |
| D3 | **The core owns the state.** Swift receives snapshots and diffs, and parses nothing | One source of truth, easy tests in Rust, the UI does not block on JSON | Partial: Swift parses nothing, but for now it holds the message windows, optimistic sends and nonce matching (`ChannelTimeline`) |
| D4 | **Network transport injected into the core** (`HttpTransport` / `WsTransport` traits). On macOS the implementation is in Swift over `URLSession`, with a `reqwest` + `tokio-tungstenite` fallback for tests | Hypothesis: the TLS and HTTP/2 fingerprint would then match Safari, so it is consistent with the claimed web client. Discordo does the same (TLS spoofing). **Unmeasured [?]** (question 9 in the research) | Transport done (Swift `URLSession`, a native fallback in `pc-cli`). TLS match with Safari still unchecked |
| D5 | **We identify as the Discord web client in Safari** (consistent `User-Agent`, `X-Super-Properties`, IDENTIFY) | The least deviation from the norm. Abaddon takes the same approach | **Not done.** Currently an explicit PaneCord identity in IDENTIFY and `User-Agent`, without `X-Super-Properties` |
| D6 | **Our own data models** (serde), `twilight-model` only as inspiration | The user API has fields and events that bot libraries lack | Done (`pc-model`, `pc-account`) |
| D7 | **SQLite cache** (rusqlite) in the core + `client_state` in IDENTIFY | An instant start with the last state and a lighter READY | Not started |
| D8 | **Message list: `NSCollectionView`** with a diffable data source. Cells first as `NSHostingView` (SwiftUI), after profiling possibly pure AppKit + TextKit 2 | Precise scroll anchoring when loading history and with variable row heights | **Changed in the implementation:** `NSTableView` with explicitly cached heights and rows in `NSHostingView` |
| D9 | **Discord markdown parser in Rust** (AST), rendering in Swift (`AttributedString`) | The logic can be tested and moved to other platforms. Swift only draws | Not started (`pc-markdown` is empty, a temporary renderer in Swift) |
| D10 | **Media (images, GIF, WebP, video) is handled by Swift**: our own pipeline with a memory + disk cache and a concurrency limit | Image decoding is native to the platform. Other clients have bugs here, so it is a quality priority | In progress: `MediaPipeline` only for avatars and icons, memory-only cache, integrated for avatars and icons |
| D11 | **Token in the Keychain** (Security.framework, through Swift) | We avoid the keyring problems that discordo and Abaddon have | Done; B1: runtime ACL migration and a memory fallback, fake backend tests; no validation against the live Keychain |
| D12 | **Distribution: a DMG signed with Developer ID and notarised, Sparkle (auto-update), Homebrew cask.** No Mac App Store | Full control, no Apple review for a client that violates Discord's ToS | Not started (only local ad hoc signing) |
| D13 | **GPL-3.0 licence, zero code from Swiftcord.** We may read and adapt Abaddon and discordo code (GPL-3.0) with attribution | Licence compatibility and a clean history | In force |

---

## Target architecture

> The diagram, the API sketch and the repo structure below are the **target** state from the start of the project. The actual architecture (e.g. `NSTableView`, no Xcode project and XCFramework, the `pc-auth`, `pc-transport` and `pc-account` crates) is described in [`architecture.md`](architecture.md).

```
┌──────────────────────── PaneCord.app (Swift) ────────────────────────┐
│  SwiftUI scenes / NavigationSplitView / glass design system          │
│  Features: Login · Guilds · Channels · Chat · Members · Settings     │
│  AppKit: MessageListController (NSCollectionView)                    │
│  Services: Keychain · Notifications · MediaPipeline · URLSession     │
│                 ▲ @Observable stores (MainActor)                     │
│                 │ diffs / events                                     │
├─────────────────┼──────────── UniFFI ────────────────────────────────┤
│                 │                                                    │
│  pc-ffi:  PaneClient (async API)  ·  EventSink (foreign trait)       │
│           HttpTransport / WsTransport (foreign traits, impl. Swift)  │
├──────────────────────────── Rust core ───────────────────────────────┤
│  pc-gateway   WS, zstd-stream, heartbeat/QoS, resume, dispatch       │
│  pc-http      endpoints, rate limiter (bucket/global/shared), retry  │
│  pc-store     in-memory state + SQLite, read states, mention counter │
│  pc-markdown  Discord markdown parser → AST                          │
│  pc-model     types (serde), snowflake, permissions                  │
│  pc-voice     (v1.0) voice WS, UDP, Opus, AEAD, DAVE                 │
└──────────────────────────────────────────────────────────────────────┘
```

### Data flow
1. The gateway receives an event, decompresses it and parses it into `pc-model`.
2. `pc-store` applies the event: it updates the state, SQLite (batched writes) and the unread counters.
3. The store emits a **diff** (`StoreChange`, e.g. `MessagesInserted{channel, ids}` or `GuildUpdated{id}`) to `EventSink`.
4. Swift hops to `@MainActor`, pulls the data it needs from the core (`client.messages(channel, range)`) and updates `@Observable`.
5. UI actions (send, edit, ack) call a core `async fn`, which makes an optimistic update in the store and then the HTTP request.

### FFI API sketch
A historical sketch; replaced by "Core contract v2" at the end of the document (e.g. instead of `EventSink` there is `next_changes()`).
```rust
#[uniffi::export(foreign)]
pub trait EventSink: Send + Sync { fn on_change(&self, change: StoreChange); }

#[uniffi::export(foreign)]
pub trait HttpTransport: Send + Sync {
    async fn send(&self, req: HttpRequest) -> Result<HttpResponse, TransportError>;
}

#[derive(uniffi::Object)]
pub struct PaneClient { /* ... */ }

#[uniffi::export(async_runtime = "tokio")]
impl PaneClient {
    #[uniffi::constructor]
    pub fn new(config: ClientConfig, sink: Arc<dyn EventSink>,
               http: Arc<dyn HttpTransport>, ws: Arc<dyn WsTransport>) -> Arc<Self>;
    pub async fn login(&self, req: LoginRequest) -> Result<LoginStep, CoreError>;
    pub async fn connect(&self, token: String) -> Result<(), CoreError>;
    pub fn guilds(&self) -> Vec<GuildSummary>;
    pub async fn messages(&self, channel: u64, before: Option<u64>, limit: u32) -> Result<Vec<MessageView>, CoreError>;
    pub async fn send_message(&self, channel: u64, draft: MessageDraft) -> Result<(), CoreError>;
    // ...
}
```

### Repo structure (target)
Currently: `app/Package.swift` (SwiftPM, targets `PaneCordKit` and `PaneCord`) instead of `PaneCord.xcodeproj`, `app/PaneCordCore` with a static `libpc_ffi.a` instead of an XCFramework, no `fixtures/` directory.
```
PaneCord/
├─ core/                     Cargo workspace
│  ├─ crates/pc-model
│  ├─ crates/pc-http
│  ├─ crates/pc-gateway
│  ├─ crates/pc-store
│  ├─ crates/pc-markdown
│  ├─ crates/pc-ffi          cdylib/staticlib + UniFFI
│  └─ crates/pc-cli          debug CLI (login, event dump, replay)
├─ app/
│  ├─ PaneCord.xcodeproj
│  ├─ PaneCord/              App, Features/, DesignSystem/, Services/
│  └─ PaneCordCore/          Swift package: generated bindings + XCFramework
├─ scripts/build-core.sh     cargo build + uniffi-bindgen-swift + xcframework
├─ fixtures/                 anonymised gateway event recordings for tests
└─ docs/
```

---

## Account security

Third-party clients violate Discord's ToS. The goal is to look like an ordinary web client and never generate suspicious traffic.

1. Consistent identity: `User-Agent` = `browser_user_agent` = Safari from the system. `X-Super-Properties` with the full set of fields. TLS fingerprint from `URLSession` (D4, D5).
2. **A rate limiter with no exceptions:** buckets, global, `retry_after`, `shared` handling. A hard safety stop: when the number of 4xx responses grows, we pause requests (the IP ban threshold is 10,000 in 10 minutes).
3. Behaviour like the official client: lazy subscriptions only when a channel is opened, no mass fetching of members and history, no automation.
4. Reconnect with backoff and a close code ≠ 1000/1001. Resume instead of a fresh IDENTIFY when possible.
5. Login primarily through QR remote auth, or password + MFA with captcha handled in `WKWebView`. No manual token pasting as the default path.
6. A clear warning in the README and on first launch.

**Status (2026-11-09):** item 1 is not done (an explicit PaneCord identity instead of Safari, TLS unmeasured). Item 2 partial: buckets, global and `retry_after` work, there is no hard 4xx safety stop. Item 3: we do not send guild subscriptions yet, history is fetched in pages only when a channel is opened. Item 4: backoff with jitter and resume work, and the close on reconnect does not use 1000/1001. Item 5: QR only. Item 6: the warning is in the README, not yet in the app.

---

## Phases

### Phase 0: foundation
- Cargo workspace and empty crates, Xcode project, Swift package `PaneCordCore`.
- `scripts/build-core.sh`: Rust build, bindings, XCFramework. The app calls `PaneClient.version()`.
- Foreign traits `HttpTransport` and `WsTransport` implemented on `URLSession`, with a round-trip test.
- CI on GitHub Actions (macOS runner): `cargo fmt/clippy/test`, app build.
- **A UI skeleton with glass on mocks:**
  - `NavigationSplitView`: guild column, channels, chat, member panel,
  - a floating message field (`glassEffect`),
  - toolbar,
  - window background.
- Project rules (`CONTRIBUTING.md`): code style, commit convention, AI policy.

**Done when:** `xcodebuild` builds the app with the core, and the mock UI looks like the target.

**Status (2026-11-09):** done in the SwiftPM variant: `scripts/build-core.sh` + `scripts/swiftw` + `scripts/bundle-app.sh`, a static library instead of an XCFramework, CI for Rust and both Swift packages. `CONTRIBUTING.md` exists, without rules on the commit convention and the AI policy.

### Phase 1: login and connection
- `pc-http`: client, headers (Super Properties), rate limiter, retry, error mapping (including `40333`, `10008`).
- Login: `/auth/login`, MFA (TOTP, SMS, backup), new-location authorisation, captcha in `WKWebView`, QR remote auth. Token in the Keychain and logout.
- `pc-gateway`: zstd-stream, Hello and heartbeat (with jitter and QoS), IDENTIFY with capabilities and `client_state`, READY + READY_SUPPLEMENTAL, resume and reconnect, handling of all close codes.
- `pc-store`: accepting READY (guilds, channels, roles, users, DMs, relationships, read states, settings). SQLite and starting from cache.
- `pc-cli`: login and an event dump to `fixtures/` (anonymised), replay in tests.

**Done when:** we log in (including with 2FA and captcha), the connection survives Mac sleep, a network change and reconnect, and a restart shows data from the cache before the gateway finishes READY.

**Status (2026-11-09):** partial. Done: QR remote auth (confirmed on a real account), token in the Keychain, logout (local + a remote attempt), `pc-http` with a rate limiter and 401/429 mapping, `pc-gateway` with zstd-stream, a jittered heartbeat, resume, reconnect and close codes, READY → an atomic navigation snapshot. Missing: `/auth/login`, MFA, new-location authorisation, CAPTCHA in `WKWebView`, `X-Super-Properties`, capabilities and `client_state` in IDENTIFY, QoS handling (op 40), reaction to sleep and network change, SQLite, fixtures and replay in `pc-cli` (the CLI has only probes). READY_SUPPLEMENTAL is handled by the integrated `pc-account`.

### Phase 2: navigation
- Guild list (folders, order, icons, animated icons), DMs and groups, unread and mention icons.
- Channel list: categories, types (text, announcements, forum, media, voice as a placeholder), **permissions** (visibility computed in Rust), mutes, category collapsing.
- Channel header, topic, pins. Quick switcher (⌘K).
- Navigation state and window restoration, multiple windows and a channel pop-out.

**Done when:** navigation matches the official client, and the unread indicators agree with reality.

**Status (2026-11-09):** started. Real servers (from READY), channels (REST when a server is opened, filtered only by type), DMs, categories and collapsing them, ⌘K. Integrated: folders, DM order, presence, icons and avatars (`pc-account`, `MediaPipeline`); matching a full account needs a comparison after launching a new build. Missing: permissions, unread and mentions, mutes, pins, multiple windows.

### Phase 3: messages (the MVP core)
- `MessageListController` (`NSCollectionView`): history in both directions, scroll anchoring, jump to a message, grouping by author and time, day separators, "new messages".
- `pc-markdown`: full Discord markdown (formatting, headings, lists, quotes, code blocks with highlighting, spoilers, mentions, channels, emoji, `<t:…>` timestamps).
- Embeds (rich, images, video, links), attachments (images, video, files, voice messages with playback), stickers, reactions (adding and a list), replies, forwards (snapshots), polls (voting), system messages.
- Sending: a composer (floating glass) with autocomplete for mentions, channels and emoji, reply, edit (↑), delete, optimistic messages and retry, a "typing…" indicator.
- Ack and read states, mention counters (logic in the core).
- Member list: lazy (`GUILD_MEMBER_LIST_UPDATE`), roles, statuses, user profile (popover).
- `MediaPipeline`: cache, downsampling, animations, concurrency limit.

**Done when:** smooth scrolling (120 Hz) on a long, heavy channel, and RAM and CPU profiling fits the budget (see "Quality").

**Status (2026-11-09):** started. `MessageListController` exists, but on `NSTableView` (see D8): history backwards with scroll anchoring, grouping by author and time, day separators. Sending text with a nonce, optimistic messages and retry. Live `MESSAGE_CREATE` for the open channel. Reactions, attachments, the member list and "typing…" are visible only on mock data. Missing: `pc-markdown`, embeds, editing, deleting, read states and ack. Profiling was not done.

### Phase 4: a complete text client
- Threads (list, joining, archives, creation), **forums and media channels** (post list, tags, sorting, post creation).
- Attachment upload (cloud upload, drag & drop, pasting, progress, spoiler), emoji picker, sticker picker, GIF (Discord's search).
- Message search (filters `from:`, `in:`, `has:`…), mention inbox.
- macOS notifications (`UNUserNotificationCenter`) consistent with `user_guild_settings`, Focus, Dock badge. Notification settings per server and channel.
- Friends and relationships (adding, requests, blocking), status and custom status, profile editing (basic).
- Invites (joining, creating), basic moderation (kick, ban, timeout, deleting messages).
- App and account settings: appearance, notifications, privacy, keyboard shortcuts.
- Multi-account (switching).

**Done when:** an ordinary user can use PaneCord as their only client, voice aside.

### Phase 5: themes, polish, MVP release
- **Themes:** at the start only a clean light and dark Liquid Glass theme (following the system, with an optional Light/Dark/System choice). No coloured wallpapers or gradients. The extended theme engine (accent, backgrounds, density, import and export) comes later.
- Accessibility: VoiceOver, Reduce Transparency/Motion, Increase Contrast, "show borders", Dynamic Type where possible.
- Localisation (EN, PL at the start).
- Crash reporting **local** (opt-in, no telemetry), a diagnostic log for export.
- Signing, notarisation, Sparkle, Homebrew cask, a project site, a decision on making the repo public.

**Done (MVP):** a public 1.0-beta release.

**Status (2026-11-09):** there is only the Light/Dark/System appearance choice and message density. A translucent Liquid Glass interface with Reduce Transparency and Increase Contrast support is in progress, integrated for avatars and icons. The rest of the phase is not started.

### v1.0: voice
- Verification of Rust DAVE (`davey`, `dave-e2ee`) or FFI to `libdave` (C++, MIT).
- `pc-voice`: voice WS v8/v9, UDP and IP discovery, `aead_aes256_gcm_rtpsize` / `aead_xchacha20_poly1305_rtpsize`, Opus, jitter buffer, **DAVE** (without it we get 4017).
- Audio in Swift (AVAudioEngine / Core Audio, device selection, push-to-talk, VAD, noise reduction, per-user volume).
- UI: voice channels, speaker list, a floating call panel (glass), calls in DMs.

### v1.x: video and screen share
- Camera (VideoToolbox, H264/H265/AV1), simulcast, receiving multiple streams.
- Go Live through ScreenCaptureKit (with application audio, which is exactly what Vesktop lacks on macOS).

### Later
Plugins (API + sandbox), extended themes, fake emoji, iOS and iPadOS (the same core), Linux and Windows (core + other UI).

---

## Quality and budgets

| Metric | Target |
|---|---|
| RAM, large account (100+ servers), after 10 minutes of browsing | **< 200 MB** |
| Cold start to a UI from cache | **< 1 s** |
| Scrolling a long channel with media | no dropped frames at 120 Hz |
| Time from sending to the message appearing (optimistically) | instant |

- **Tests:** unit tests in Rust (parser, store, rate limiter), replay tests on recorded gateway fixtures, markdown snapshot tests, UI tests for critical paths (login, sending).
- **Profiling** in every phase from 3: Instruments (SwiftUI, Allocations, Time Profiler).
- **Code review** of every PR, CI must be green.

---

## Core contract v2 (after the council, 2026-11-09)

The council (Opus 5.5 high: 6/10, GPT-6.1 Sol high: 6/10) agreed that the phase 0 contract would not survive a real gateway. Before phase 1 the rules below apply. They take precedence over the API sketch above.

**Transport (pull, ordered, bounded):**
- `WsConnection::receive() -> Result<WsFrame, TransportError>` is pull-based and mirrors `URLSessionWebSocketTask.receive()`. It is called **only** by one dedicated reader task in Rust, which passes frames to a **bounded** queue (about 256 entries). `receive()` never goes directly into `select!`.
- `send()` is called by one writer task, sequentially. The call finishes after the frame has actually been sent, and errors are propagated.
- `connect(url, headers, max_message_bytes)` takes a message size limit. In URLSession we set `maximumMessageSize` to about 64 MiB, because the default 1 MiB is not enough for a large READY.
- A close code from the server (e.g. 4004) is returned as `TransportError::Closed { code, reason }`. `close(code)` is idempotent. We never close with 1000/1001 except on logout.
- `WsListener` (push into an unbounded channel) is removed. The internal traits in `pc-transport` and the native fallback get the same shape.
- Errors are structured: `TransportError { Network, Timeout, Cancelled, Closed{code,reason}, TooLarge }`. `CoreError { Http{status,code,message}, RateLimited{retry_after_ms,global}, CaptchaRequired{...}, AuthInvalid, Network, Cancelled, InvalidState, NotImplemented }`. Cancellations and timeouts do not count toward the 4xx ban threshold.
- `HttpRequest` has `timeout_ms`. HTTP statuses, including 429, come back as responses; retry and rate limiting are done by Rust. The transport does not retry non-idempotent operations.

**Runtime:**
- One process has one `static RT: OnceLock<tokio::runtime::Runtime>` (multi-thread, 2–4 named workers, `enable_all`), which is never dropped. Every exported async function runs `RT.spawn(work).await` and is otherwise thin. Everywhere `RT.handle().spawn`, never an ambient `tokio::spawn`. CPU work must not run on Swift threads.

**State changes (Swift pulls them):**
- `async fn next_changes() -> Option<ChangeBatch>` returns `ChangeBatch { epoch, seq, changes }`. Rust accumulates and merges changes: invalidations as sets, badges by a "last wins" rule, operations on open channels in order. When the UI is busy, batches simply grow, so we get backpressure for free and without reference cycles. After `shutdown` it returns `None`.
- `Change`: `Reset` (READY, a fresh IDENTIFY, an account change), `Connection{state}`, `GuildListInvalidated`, `ChannelListInvalidated{guild}`, `Badges{entries}`, `Messages{channel, ops: Vec<MessageOp>}` (open channels only), `Typing`, `MemberList`, `TokenRefreshed{token}`, `SessionInvalid{reason}`.
- `MessageOp`: `Upsert`, `Remove`, `PendingResolved{nonce, message}`, `PendingFailed{nonce, error}`, `WindowReplaced{snapshot}`.
- The fast paths (messages, badges, typing, members) carry the data in the batch. Rarely changing structures (the guild and channel list) arrive as an invalidation, after which Swift calls synchronous in-memory queries. Every snapshot carries `seq`, and Swift ignores a delta with `seq <= snapshot.seq`.
- Logs do not go through the state channel. We use `tracing` writing to a file in `cache_dir`.

**State ownership:**
- The core owns a channel's message window, including pending messages and matching by `nonce` (`send_message` returns the nonce, and the result arrives as a `MessageOp`). Swift only displays a projection. Opening and closing a channel (`open_channel`/`close_channel`) drives the guild subscriptions.
- The store has one writer task (the only authority over mutation). Reads go through an `RwLock` with short locks. We parse READY in `spawn_blocking`, swap the new state in atomically and emit `Reset`. The heartbeat runs in a separate task.
- SQLite: a separate writer thread (WAL, batched transactions). **`client_state` versions are written in the same transaction as the data they describe.** The cache is keyed by user id, and `PRAGMA user_version` drives migrations.
- Models tolerate unknown values: unknown channel and message types are `Unknown(n)`, unknown events are ignored, and partial updates have their own models, e.g. `MESSAGE_UPDATE` is not a full `Message`.
- IDs are `u64` through `uniffi::custom_type!(Snowflake, u64)`, that is `UInt64` in Swift. We pass data as Records, never as per-message objects.

**Lifecycle:** `start(token)`, `shutdown(logout)`, `system_event(DidWake | WillSleep | NetworkChanged | AppActive)`. Swift objects passed to Rust never hold a strong reference to the owner of `PaneClient`.

**D4 is a hypothesis, not a guarantee:** URLSession stays as the transport on macOS, but we have not yet measured the fingerprint match with Safari. An integration test with a real HELLO over `compress=zstd-stream` is required.

### Contract v2 status (2026-11-09)

- **Done:** pull-based `receive()` with one reader task and a bounded queue of 256 frames, one writer task, `max_message_bytes` (64 MiB for the gateway), `TransportError::Closed{code,reason}`, `WsListener` removed, structured `TransportError` and `CoreError`, `HttpRequest.timeout_ms`, retry and rate limiting in Rust, a global runtime (3 named workers), `next_changes()` with `ChangeBatch{epoch,seq,changes}` and merging, `Reset` after an atomic READY swap in `spawn_blocking`, `open_channel`/`close_channel`, records and `u64` IDs, `start`/`shutdown(logout)`, tolerance of unknown enums and a partial `MESSAGE_UPDATE` in the models. An integration test of HELLO over `zstd-stream` exists as an opt-in test.
- **Deviations:** the message window, pending messages and nonce matching are in Swift, and `send_chat_message` returns the message directly instead of `PendingResolved`. `open_channel` only filters `MESSAGE_CREATE` delivery and does not drive guild subscriptions. IDs are a plain `u64`, without `custom_type!(Snowflake)`. Logs go through `tracing`, but the app does not enable `init_logging`.
- **Not done:** emitting `Badges`, `Typing`, `TokenRefreshed`, `ChannelListInvalidated`, `MemberList`; the `Remove`, `Pending*` and `WindowReplaced` operations; SQLite with `client_state` and `user_version`; a single writer task for the store; reacting to `system_event`; excluding cancellations from the 4xx threshold (the threshold itself does not exist).
