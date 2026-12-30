# Architecture

This document describes **what is implemented in the repository today**.

Reconciled against committed `main` at `6d9eeb7` (2026-11-18).

## Overview

```
┌──────────────────────────── PaneCord.app (Swift) ────────────────────────────┐
│ PaneCord (executable)       PaneCordApp: window, menus, LoginView ↔ RootView  │
│ PaneCordKit (library)                                                         │
│   Stores    AppSession (sign-in, Keychain, change loop) · AppModel (MainActor)│
│             ChannelTimeline (message window, optimistic sends)                │
│   Services  DiscordClientService ← CoreDiscordClient (real) | MockDiscordClient│
│             SessionKeychain · MediaPipeline (session-scoped CDN)             │
│   Features  NavigationSplitView: GuildRail · ChannelSidebar · ChatView        │
│             MessageListView = NSTableView + NSHostingView rows · inspector    │
├────────────────────────────────── PaneCordCore (Swift package) ──────────────┤
│   Generated UniFFI bindings (Swift 5 mode) · URLSessionHttpTransport          │
│   URLSessionWsTransport · PaneCordFFI C module · lib/libpc_ffi.a              │
├───────────────────────────────────── UniFFI 0.32 ────────────────────────────┤
│ pc-ffi      PaneClient, QrLogin, records, global Tokio runtime                │
│ pc-auth     QR remote auth        pc-gateway  user gateway session            │
│ pc-http     REST + rate limits    pc-store    ChangeHub + NavigationStore     │
│ pc-model    serde types           pc-transport traits, bounded socket pump    │
│ pc-account  account projection (exported through UniFFI)                          │
│ pc-markdown bounded AST parser    pc-cli  debug probes (native transport)     │
└───────────────────────────────────────────────────────────────────────────────┘
```

Swift owns the Keychain and the UI. Discord hosts are reached through the Rust Chromium transport (`pc-transport`, `chromium` feature); the Swift `URLSession` transports remain the fallback and serve other hosts. Rust owns protocol logic: QR remote auth, the gateway session, REST requests with rate limiting, and a small navigation snapshot.

## Rust workspace (`core/`)

| Crate | Role | Used by the app today |
|---|---|---|
| `pc-transport` | `Http`, `WsConnector`, `WsConn` traits; `GatewaySocket` pump; optional `native` (reqwest + tokio-tungstenite) and `chromium` (wreq + BoringSSL) features | yes (traits and `chromium`) |
| `pc-auth` | Discord remote-auth (QR) handshake | yes |
| `pc-gateway` | Gateway connection, zstd-stream decoding, heartbeat, resume, reconnect | yes |
| `pc-http` | REST client: auth header, per-route/bucket/global rate limits, cancellation, logout | yes |
| `pc-model` | serde models (snowflakes, users, channels, messages, partial updates, dispatch parsing) | yes |
| `pc-store` | `ChangeHub` (coalescing change stream) and `NavigationStore` (READY snapshot) | yes |
| `pc-ffi` | UniFFI surface: `PaneClient`, `QrLogin`, records, errors, global runtime | yes (static library) |
| `pc-account` | Account projection from READY/READY_SUPPLEMENTAL/dispatches: users, presence, guild icons, folders (legacy + settings proto field 14), DM order | **yes** |
| `pc-markdown` | Bounded Discord-markdown AST and `plain_text()` | only for notification previews; the message renderer is still Swift |
| `pc-cli` | Debug probes: `version`, `http-get`, `gateway-probe`, `auth-probe` | developer tool only |
| `uniffi-bindgen` | Generates Swift bindings, header and modulemap | build tool |

Workspace lints forbid `unsafe_code` and warn on all Clippy lints (CI runs Clippy with `-D warnings`).

### Runtime

`pc-ffi` creates one process-wide Tokio multi-thread runtime (`OnceLock`, 3 workers named `panecord-core`, `enable_all`) that is never torn down. Exported async functions spawn their work onto it and await the join handle, so Rust work does not run on Swift's executor threads. READY parsing and zstd decoding run in `spawn_blocking`.

### Transport contract

Swift implements three UniFFI foreign traits: `HttpTransport`, `WsTransport` and `WsConnection` (wrapped in `WsConnectionHandle`).

- **HTTP:** `URLSessionHttpTransport` returns every status code (including 429) as a response. Retries and rate limiting are Rust's job. `HttpRequest.timeout_ms` maps to `URLRequest.timeoutInterval`.
- **WebSocket is pull-based:** `receive()` mirrors `URLSessionWebSocketTask.receive()`. In Rust, `GatewaySocket` runs exactly one reader task that forwards frames into a **bounded queue of 256 frames** and one writer task that sends frames sequentially and reports each result. When the queue is full, the reader stops pulling, which applies backpressure to the socket.
- **Message size limits:** the gateway connects with a 64 MiB maximum message size; the remote-auth socket uses 64 KiB.
- **Close codes** from the server are surfaced as `TransportError::Closed { code, reason }`; `close()` is idempotent on the Swift side.
- **Ephemeral sessions:** both transports use `URLSessionConfiguration.ephemeral` with no URL cache, no cookie storage and no credential storage.
- **Errors** are structured: `TransportError { Network, Timeout, Cancelled, Closed, TooLarge }` and `CoreError { Http, RateLimited, CaptchaRequired, AuthInvalid, Network, Cancelled, InvalidState, NotImplemented }`.

### Gateway session (`pc-gateway`)

- Connects to `wss://gateway.discord.gg/?v=9&encoding=json&compress=zstd-stream` with one zstd context per connection.
- Heartbeat: first beat after a random jitter, then every `heartbeat_interval`; a missing ACK forces a reconnect. Handles op 1 (heartbeat request), op 7 (reconnect), op 9 (invalid session), op 11 (ACK).
- Resume (op 6) uses `resume_gateway_url` only after validating it is `wss://` on `discord.gg` or a subdomain, without credentials or a custom port.
- Close codes: 4004 → `AuthInvalid` (terminal); 4007/4009 → drop resume state and re-identify; 4010–4014 → terminal configuration error. Other failures reconnect with exponential backoff (1 s doubling up to 32 s, plus up to 1 s jitter); invalid session waits 1–5 s. Backoff resets only after a connection stayed up for 60 s.
- **IDENTIFY presents the official desktop client:** it carries `capabilities` and the same properties REST sends as `X-Super-Properties`, and the heartbeat is the desktop pair (opcodes 41 and 40) rather than a bare opcode 1. See [client identity](client-identity.md).

### REST (`pc-http`)

- Endpoints in use: `GET /users/@me`, `GET /users/@me/channels`, `GET /guilds/{id}/channels`, `GET /channels/{id}/messages` (limit 1–100, optional `before`, `after` or `around`, results sorted ascending), `POST /channels/{id}/messages` (content, `nonce`, `enforce_nonce`, optional reply reference), `POST /channels/{id}/messages/{message}/crosspost`, `POST /channels/{id}/followers`, `PATCH /users/@me` (profile), `PATCH /users/@me/settings` (account preferences), `POST /auth/logout`. The full route list is in [basic actions](basic-actions.md).
- Rate limiting: requests for the same route are serialized; buckets from `X-RateLimit-Bucket` are shared per major resource; a global limit blocks all routes. 429s are retried up to 3 times; if the required wait exceeds 10 s the call returns `RateLimited` instead of sleeping. A failed non-idempotent POST at the transport level is not retried.
- 401 maps to `AuthInvalid` and pushes `Change::AuthInvalid` to the change stream. Error messages are truncated and never include the token.
- `cancel()` makes all in-flight and queued requests return `Cancelled`. `logout()` bypasses that flag, sends `POST /auth/logout` with a 5 s timeout and ignores the result.
- A bounded local invalid-response breaker is implemented; see [B4 limiter details](#bounded-http-limiter-and-invalid-response-breaker-b4-subset). Shared-bucket concurrency reservations remain future work.

### Change stream (`pc-store::ChangeHub`)

Swift pulls state changes with `PaneClient.next_changes() -> ChangeBatch?` (`{ epoch, seq, changes }`). While Swift is busy, the hub coalesces pending changes: one latest `Connection` state, de-duplicated invalidations, merged badges, appended message ops per channel. `Reset` clears everything pending. After `shutdown`, `next_changes` drains and then returns `nil`.

What is actually emitted today:

| Change | Source |
|---|---|
| `Connection { state }` | gateway connecting / resuming / ready / disconnected |
| `Reset` | READY applied atomically to `NavigationStore` (new epoch) |
| `AccountInvalidated` | Coalesced invalidation after settings, presence, profile, guild and DM updates. Swift refreshes metadata without rebuilding navigation selection. |
| `GuildListInvalidated` | after READY |
| `MemberListChanged { guild }` | `GUILD_MEMBER_LIST_UPDATE` and member-list selection; Swift re-reads the member list (one read in flight, later changes collapse into one more) instead of a full account refresh |
| `ChannelsChanged { guild }` | Guild channel/thread projection invalidation consumed by the Swift adapter with local rereads and REST fallback |
| `Messages { channel, ops }` | Full `Upsert` after create/update/reaction events and `Remove` after deletes for currently open channels |
| `Notification { event }` | Incoming message candidate with desktop eligibility computed from cached guild and channel settings. Swift records inbox entries and applies local delivery preferences. [Delivery rules](notifications.md) |
| `AuthInvalid` | gateway close 4004 or REST 401 |
| `SessionInvalid { reason }` | READY could not be decoded, or the gateway task stopped with an error |

`ChannelListInvalidated`, `Badges`, `Typing`, `TokenRefreshed` and the `MessageOp` variants `PendingResolved`, `PendingFailed`, `WindowReplaced` exist in the API and are covered by hub tests, but **nothing emits them yet**. Partial updates/reactions are merged through the bounded message cache before projection.

### Records and ownership

All data crosses the bridge as UniFFI **records** (value types) with IDs as `u64`/`UInt64`; there are no per-message objects. Records in use: `NavigationSnapshot` (`GuildSummary`, `ChannelSummary`), `AccountUser`, `AccountChannel`, `ChatMessage`, `MessageView`, `ChangeBatch`.

Swift and Rust share responsibility for the message window.

- **Rust owns:** the gateway session, the REST client (and therefore the token in memory), and `NavigationStore` (current user id, guild names, READY channels).
- **Rust retains a bounded message merge cache:** history snapshots merge with gateway updates using epoch/mutation tickets and tombstones before projection. Guild channel lists and DM lists are fetched over REST on demand by the committed Swift adapter. Rust also exposes a local guild channel projection; see [B7 bridge](channel-ffi.md).
- **Swift owns:** message windows per channel (`ChannelTimeline`), optimistic sends, nonce matching between the REST response and the gateway echo, retry of failed sends, selection and navigation state, and appearance settings.
- There is no persistent account/message cache (SQLite) and `ClientConfig.cache_dir` is passed empty. `init_logging` exists in `pc-ffi` but the app does not call it, so no log file is written.
- `system_event(DidWake | NetworkChanged)` coalesces a watch signal to the active gateway. Other system events currently have no effect.

## QR sign-in and session lifecycle

1. `PaneClient.begin_qr_login()` starts `pc-auth` on the remote-auth gateway. Rust generates an RSA-2048 key, answers the encrypted nonce challenge (OAEP SHA-256), checks that the server-reported fingerprint matches the local key, and only then emits `QrCode { url }`.
2. Swift renders the QR locally with Core Image. The user scans it in the official Discord mobile app and approves the login **on the phone**. `PendingApproval { username }` is shown in the meantime.
3. Rust exchanges the ticket over REST and decrypts the token. A CAPTCHA response to this ticket exchange is reported as a failure, never as a token (password sign-in and account actions can solve one: [account-platform.md](account-platform.md)). Timeout and cancellation have their own messages; the user can retry.
4. `AppSession.connect` starts the client, checks the account with `GET /users/@me`, and waits up to 40 s for READY. Only then is the token saved to the macOS Keychain (generic password; creation supplies `WhenUnlockedThisDeviceOnly`, which is not enforced by the file-based macOS backend).
5. `SessionKeychain` serializes reads and writes. The system backend requests a new access object and writes the `acl-v2` marker together in one in-place update for legacy entries. A failed update preserves the existing item. Explicit removal clears the in-memory fallback even on a reported deletion error.
6. **Non-fatal persistence failure:** after a validated login, save is retried. If it still fails, the session stays open and the existing warning banner says secure persistence could not be confirmed and another login may be needed after restart. It does not claim that an older disk credential was removed. A successful save clears the persistence-failure state. The internal copy/add/update/delete backend seam permits deterministic tests without Security I/O.
7. **Restore:** after the first-launch risk notice has been accepted, a stored token is used without showing a QR code. A network failure keeps the stored token so "Try Again" retries it; an authentication failure removes it and returns to QR sign-in.
8. **Revocation:** `AuthInvalid` (gateway 4004 or REST 401) during a session cancels pending work, removes the stored credential and returns to the login screen with an explanation.
9. **Sign-out** (**Account → Sign Out**): cancels pending requests, shuts the client down, attempts `POST /auth/logout` in the background (best effort, tracked separately from local cache cleanup) and removes the Keychain item locally regardless of the network. If removing the Keychain item fails, the error is shown.

The token is passed to Swift once (in `QrLoginEvent.Completed`) so it can be stored; it is not logged by Rust.

## Swift app

- `AppSession` (`@MainActor @Observable`) runs sign-in, restore and sign-out, and a long-lived loop over `next_changes()`. It handles Reset/epoch transitions, `Connection`, account/guild invalidations, ordered `Messages` upsert/remove batches for the selected channel, `AuthInvalid` and `SessionInvalid`. It consumes `ChannelsChanged` through scoped projection refreshes and coalesces narrow account deltas; remaining unused variants are ignored.
- `AppModel` holds navigation state; `CoreDiscordClient` (an actor) adapts `PaneClient` to `DiscordClientService`. Guilds come from the READY snapshot, channels are loaded over REST when a guild is opened in this baseline. Member presentation uses the matching partial projected list; opcode 37 subscribes to the first 100 slots of the selected channel, not a complete guild member list.
- `ChannelTimeline` pages history 50 messages at a time, coalesces concurrent "load older" requests, refreshes the newest window when a cached channel is reopened, and keeps gateway messages that arrive while a REST page is loading.
- **Message list:** `MessageListView` is an `NSViewRepresentable` over an **`NSTableView`** with explicit, cached row heights and scroll-anchor restoration when history is prepended. Rows are SwiftUI views in `NSHostingView`. Only a message added directly below the rows on screen slides in; every other scroll, including the reader's own, ends that slide first, because a running clip-view animation overwrites later positions. Row heights change without AppKit's default row animation, which would move the rows after the scroll position had already been corrected.
- Layout is a SwiftUI `NavigationSplitView` with an inspector for the member list (hidden by default for real sessions). The composer uses SwiftUI `glassEffect`.
- `MockDiscordClient` provides a deterministic seeded corpus for tests and as `AppModel`'s default service; the shipped app always starts with the real sign-in flow.
- Message text is rendered by a minimal Swift renderer (`MessageContent.swift`), not by `pc-markdown`. It resolves inline code spans and backslash escapes before the Foundation parse: a run of n backticks opens a span closed by the next run of exactly n backticks, rendered monospaced with every other inline rule suppressed, and an unclosed span stays literal; a backslash before ASCII punctuation renders the character and drops the backslash. Neither rule fires inside a code span or a fenced block.

## Account and media integration

The following are now wired into `pc-ffi` / `CoreDiscordClient`; live-account fidelity still needs comparison after reopening the new build:

- `core/crates/pc-account` — account projection: folders (legacy settings and settings proto field 14), DM ordering, presence merge, READY_SUPPLEMENTAL, partial user updates, the application ids the gateway names for commands, and the account preferences. Exported through `account_projection` and user lookup records, with `AccountInvalidated` change batches. `USER_SETTINGS_UPDATE` is folded with one rule set: an absent key leaves the stored value, `custom_status: null` clears the custom status, and a value that is not an object is ignored rather than treated as a clear. The custom status is stored as a kind-4 activity with the text in `state` and the emoji name in `name`, a field kind 4 never uses otherwise. `UserSettings` models `theme`, `locale`, `message_display_compact`, `inline_attachment_media`, `render_embeds`, `gif_auto_play` and `animate_emoji`, each `None` until the gateway reports it; a key the projection does not model is ignored.
- `MediaPipeline` uses ephemeral HTTP, host/redirect validation, size-limited downloads and ImageIO decoding. A validated login owns a fresh opaque UUID namespace under `Caches/app.panecord.PaneCord/Media-v2`, with a selectable disk-cache target (256 MiB by default). Neither tokens nor account IDs form directory names; no remote cache access is available before validation. Decoded cache target is 64 MiB, with a separate shared 64 MiB animation-frame lease budget and four concurrent downloads. These targets do not bound total process RSS. Last-consumer cancellation, memory-pressure cache eviction and animation fallback are implemented; see [media-budget.md](media-budget.md).
- Teardown logically invalidates ownership synchronously, cancels consumers, clears memory/signatures/refresher, clears EmojiStore and dismisses/releases the viewer. Disk reads/writes/trim/purge run on a dedicated serial utility queue outside the lifecycle lock. Physical purge is asynchronous and best effort, ordered after previously submitted I/O; stale results cannot repopulate the new session. Expiry is checked before queued disk access and delivery. Tests use `waitForDiskOperations()` before checking physical cleanup; lifecycle return does not guarantee deletion. See [media-disk-io.md](media-disk-io.md). Mock media remains local and memory-only. Local Save checks viewer ownership before and after loading; allowed CDN inline video/gifv uses player-owned private file leases; no remote URL reaches AVPlayer. See [video-playback.md](video-playback.md).
- Legacy unscoped `Media` and prior crash namespaces are never read, imported or reused; they are deleted only when the person clears the cache. Otherwise only the pipeline's owned namespace is purged. Deletion failures/exit can leave bytes; there is no secure erase or root scavenger. Queued I/O/uncooperative downloads can delay resource closure. Chunked transport buffering and broader URLSession resource ownership remain follow-up work.
- Translucent Liquid Glass frontend (`DesignSystem/Translucency.swift` and related view changes), integrated into the main view; see [DESIGN.md](../DESIGN.md).

Normal veil opacity is sidebar 0, panel 0.12 light / 0.18 dark, content 0.28 light / 0.30 dark. Increase Contrast uses 0.50 / 0.80 / 0.92 respectively; Reduce Transparency uses 1. These are current code values, not a redesign of `DESIGN.md`.

Known gaps: full member list/subscriptions, complete mention automations, complete permission coverage and explicit DM favorites. Animated image decoding/playback is implemented with the budget/fallback above; rendered-window behavior still needs manual verification.

### Gateway cancellation and READY ordering

`Inbound` owns the socket, persistent zstd decoder and optional blocking decode handle. Cancelling a read future (for example on a member selection change) leaves the consumed frame and decoder in that handle; the next read awaits the same work. There is at most one decode in flight, preserving socket backpressure. On connection teardown already-running blocking decode work may finish, but cannot publish events.

READY account/navigation projection and later dispatches share the FIFO bounded event queue. Its acknowledgement enables subscription replay; the gateway continues reading ACK/control frames and supervising heartbeat while it is pending. A full event queue still applies backpressure. Fallback user settings are fetched in a session-owned task and returned through a bounded result queue to the projection owner. The owner checks the navigation epoch before applying settings serially with gateway events; a new READY aborts the previous fetch, and session exit aborts and joins it. Only periodic heartbeats set/check the outstanding-ACK flag; a server request sends the latest sequence without advancing that deadline.

### History snapshot ordering (B3)

`MessageCache` issues a snapshot ticket before history HTTP starts: cache epoch, channel incarnation and a monotonic gateway mutation mark. Completion merges under the cache mutex and projects the merged page, preserving newer cached edits/reactions and excluding bounded deletion tombstones (1024 IDs per channel). Channel metadata shares the cache's 16-channel LRU lifetime; mutation marks retain only cached rows and tombstones. Closing or evicting a channel invalidates its tickets, including after reopening. Stale tickets return an empty page. Partial updates to uncached rows remain unsupported (1500 cached messages per channel); tombstone overflow can no longer protect the discarded IDs.

History completion and channel close acquire open-channel membership before the message mutex. READY holds the message mutex across cache reset and navigation epoch publication, so new snapshot tickets cannot observe the old cache epoch after the new navigation epoch is published. RESUMED does not reset the cache. No mutex is held across HTTP awaits.

Swift consumes Reset and epoch transitions once per batch, discards older-epoch batches, evicts unprotected inactive timelines and synchronously advances the visible timeline generation before scheduling its newest-page request. History completions and sends from an older timeline generation cannot apply. A disjoint newest page replaces the old window (an empty page clears it); overlapping pages merge with gateway mutations winning. Reconciliation uses the existing update/anchor path rather than reload-to-bottom. Gateway nonce echoes settle pending sends; late POST success/failure preserves confirmed edits, even when subsequent gateway upserts omit the nonce. No persistence or full Rust-owned window is introduced.

### Bounded HTTP limiter and invalid-response breaker (B4 subset)

`pc-http` keeps route gates and bucket mappings in one limiter registry. Numeric message IDs become `:message_id`; methods, literal children such as `search`/`pins`, other path components and channel/guild major IDs stay distinct. Each caller retains its gate Arc across transport awaits, cooldown waits and retries. Cleanup only removes registry-only gates without a live cooldown, so a queued or in-flight caller cannot acquire a parallel replacement gate. Idle entries expire after ten minutes, swept on traffic at most once per minute, or earlier under capacity pressure. Gates/mappings are capped at 1024; protected-entry saturation returns the existing `RateLimited` error with a conservative ten-minute retry. Live deadline storage is separately capped at 1024; excess bucket cooldowns conservatively raise the global deadline instead of discarding protection. Bucket remapping never shortens a known cooldown. No background cleanup task is required.

The per-client invalid-response budget counts 401, 403 and 429 except 429 with `X-RateLimit-Scope: shared`. The 100th counted response trips a local rolling ten-minute breaker for subsequent ordinary authenticated sends, including retries and requests queued behind gates. The triggering 401/403 retains its existing authentication/HTTP error; later blocked calls map through the unchanged `pc-http::Error::RateLimited` → `CoreError::RateLimited` bridge (`global=true` means this client-wide pause). The retry interval ends when the oldest retained counted response expires. At most 100 timestamps are retained; already-in-flight completions retain the latest 100 and can extend the pause. This is PaneCord's conservative operational default, not a statement of Discord's server enforcement threshold. Best-effort logout still bypasses normal cancellation/limiting with its existing five-second timeout. Session cancellation continues to interrupt gate waits, cooldown sleeps and in-flight transport. The breaker is in memory and lasts only for this HttpClient/session. Shared-bucket concurrency reservations (M05) and permissions remain outside this batch.

### Lifecycle liveness and diagnostic guards (remaining B4)

`AppSession` owns `SessionLifecycle`, which owns an injectable `LifecycleSource`. The production source installs an NSWorkspace wake notification and an NWPathMonitor; start replaces previous registration, and stop/deinitialization removes the observer, cancels the monitor and invalidates callbacks by generation. Only offline-to-online recovery is forwarded: the first snapshot and online interface churn are ignored. A cancellable two-second trailing debounce coalesces wake/recovery, then calls the existing `PaneClient.system_event`. Session replacement, failed connection, sign-out and window shutdown stop observation; mock sessions never start it.

Rust forwards requests through a watch channel to the existing gateway connection owner. One outstanding probe sends opcode 1 through the existing bounded single socket writer and has a five-second deadline (including enqueue time). ACK clears both that deadline and the existing periodic ACK state. Probe sends do not set or reset the periodic heartbeat flag/schedule; repeated lifecycle requests do not extend an outstanding deadline. The deadline is also supervised outside the connection loop so blocked dispatch delivery cannot suspend it. Timeout reconnects with existing resume data and selection; session cancellation drops the deadline and socket/heartbeat tasks. Requests received before the new connection's identify are absorbed because that connection is already being established. No new UniFFI API or enum cases were needed.

Launch argument hooks `-PaneCordDebugSearch`, `Tooltip`, `ScrollTop` and `ScrollUp` require the DEBUG-only mock guard. The credential-free opt-in bridge HELLO and HTTP probes remain available; HTTP parses its URL and rejects non-HTTPS and embedded user/password credentials before transport, and sends no headers or body. These probes are not invoked by normal launch. Lifecycle tests use an injected source/debounce gate and paused Rust time, with no system wake, account or external network calls. Real sleep/wake and network transitions remain unverified manually.

Lifecycle observers stop on session reset/sign-out and application termination. Closing one window does not stop the shared session while other windows remain open.

## External URL navigation (B5 link portion)

`URLOpenPolicy` is a pure Foundation decision function: reject, open a validated HTTP(S) URL, or confirm an HTTP(S) destination hidden by a supplied label / a mailto destination. It rejects credentials, unsupported schemes, missing/malformed hosts, invalid ports and control characters. It governs external navigation, not CDN downloads, internal mock playback or local save-panel file writes.

`ExternalURLRouter` is the sole terminal `NSWorkspace.open` owner. RootView installs its consuming `OpenURLAction`; independently hosted message rows and the media viewer install the same action because AppKit hosting roots do not inherit RootView's SwiftUI environment. Explicit attachment/media actions call that router directly. Rejection and cancellation are handled without falling back to a system opener. Native NSAlert uses Cancel by default; a shared main-actor guard rejects reentrant clicks while confirmation is active. Tests inject confirmation and launch closures, with no real application launches.

RichTextView supplies attributed link-run labels; embed/component buttons supply their labels directly. The detector never overwrites an existing markdown link destination. Multiple differently styled runs or emoji splits may conservatively prompt even for a visible host. Label-free URLs get validation only; this minimal parser does not establish complete masked-link coverage. Confirmation shows the parsed actual host (not author-provided display text). No material, color or translucency changes; visual light/dark and assistive-technology checks remain manual.


## Spoiler presentation and unavailable controls (B5 M15/M17)

`SpoilerParser` scans paired `||` delimiters with backslash parity, matched backtick-run code boundaries, inline-link destinations (balanced parentheses) and angle/bare URL boundaries. Unclosed delimiters remain literal in full message text. A spoiler in an inline-link label conservatively hides the entire link, including its destination. Multiline/fenced-code-containing spoilers become gated blocks before heading/quote/code splitting. This remains the minimal Swift renderer, not the planned complete Discord markdown AST; reference-link grammar and full cross-span markdown styling are not implemented.

`RichText` retains parsed source spans separately from `presentation(revealed:)`. Only the latter reaches `Text`, text selection/copy, emoji loading and the URL action's label table. Hidden spans contribute a constant `[Reveal spoiler]` native text link and no author text, external destination or emoji. That local action is consumed inside the text host; external links continue through the existing URL router and policy. Inline disclosures use native Text link semantics; block/media disclosures use native Buttons. The lazy `SpoilerPresentation.content` branch is shared with deterministic tests: its content builder is not invoked while hidden. Every attachment kind (image, video, audio, voice and file), forwarded attachments, component files/gallery items/thumbnails and spoiler-marked component subtrees use that gate. Hidden metadata, download actions, media requests and players are absent from the mounted branch. Auto-embeds for source messages containing spoilers require a separate reveal: the projection has no source range to associate a preview reliably with one text span, so all such previews are conservatively gated.

`SpoilerRevealState` is owned by row actions and shared between visible NSTableView rows and the height measurer. Keys include channel ID, message ID, content identity and text segment index; row identity also includes channel/message. Attachment edits change their key, and component subtree identity includes the component/attachment snapshot. Reveal invalidates height caches and remeasures with scroll-anchor restoration. Timeline updates prune disclosures for absent messages; navigation away and back may therefore hide content again. This is transient presentation state, not persisted account state. Reply excerpts and search snippets redact spoilers; potentially truncated reply excerpts also conceal an unmatched opening delimiter. Search attachment labels redact spoiler filenames.

Upload/gift/emoji, Add Server, microphone/deafen and unavailable voice playback are disabled with concise help; unavailable server-menu actions already disabled now also have help. Settings, send/retry/reply/edit/delete, navigation, implemented notifications/pins/search and valid file downloads retain their actions. Passive pinned rows without action handlers disable their context actions/retry with help. No colors, translucency values or overall layout were redesigned. Synthetic presentation tests establish absence of hidden payload/link/media builders, not actual VoiceOver, Full Keyboard Access or visual light/dark behavior; those manual checks remain outstanding. General viewer/video keyboard conversion remains B10/M18. B5 L04 is implemented locally; see the composer section below.

### B5 L04 — composer newline (local implementation, 2026-11-12)

The existing SwiftUI multiline TextField binds native `TextSelection`. Shift/Option-Return replaces the active compose/edit selection and restores a collapsed caret immediately after the newline without changing focus. The production mutation path is covered for start/middle/end, selected text, extended grapheme clusters, repeated insertion and compose/edit isolation. Selection is scoped to the exact text, channel and edit generation; native text writes and lifecycle changes invalidate it. Missing/stale selection falls back to the end. Plain Return retains send/save policy; marked-text Return is passed to the native field using a read-only check of the current NSTextView responder (no custom AppKit editor). Escape and reply/edit completion remain unchanged.

Native UI runtime, IME interaction, focus/caret delivery, light/dark, VoiceOver and Full Keyboard Access have not been manually verified. No app/browser launch, account, network or Keychain testing was performed.

## B6 retention, table updates and measurement boundary

B6 is partial. Ordered message batches publish once. Normal timelines retain at most 1,500 sent rows plus pending/failed delivery rows; older pagination stops at capacity and exposes `isHistoryCapped`. AppModel targets eight timelines by LRU, protecting selection, delivery rows and in-flight operations, so eight is not a hard cap. Evicted timelines are retired; revisiting reloads history. Reset preserves protected work while reconciling the selected timeline. See [timeline-retention.md](timeline-retention.md).

`NSTableView` applies ID/version-based insert/remove/targeted reload plans, including grouping neighbors. Reset/channel changes, duplicate IDs and reordered surviving IDs retain full-reload fallbacks. Height entries retain only the current identity/version/width/layout data, prune dead rows and do not retain message objects. Anchor restoration has geometry/clamping limits; native scroll/resize and media flicker need manual checks.

A GIF in a message plays once and then only while the pointer is over it (`RemoteImage.playsOnce`, `LoopingVideo`); a round that has started is played to its end. The video GIFs of Tenor and Klipy have no player between rounds, only the still picture. Emoji, stickers and the image viewer go on moving.

Text in the message list is selected by the list itself, because SwiftUI selects inside one `Text` only and every paragraph, list item and code block is its own. `SelectableText` puts a `SelectableTextView` behind each text, which reads the place of every character from `Text.LayoutKey` and paints the highlight. `MessageTable` starts a selection for a mouse-down on a text and hands the drag to `MessageTextSelection`, whose ends are a row, a text in that row and a UTF-16 offset. The selection therefore runs across texts and messages, scrolls the list at its edges and keeps rows that have scrolled away. When a layout does not match its text, that text cannot be selected, so a copy never differs from what is highlighted. Text outside the list, such as in a sheet, keeps SwiftUI's own selection.

`Text` draws only stills, so an animated custom emoji inside a text leaves its room free and `MovingEmoji` lays the playing image over it. This follows the account's animated-emoji setting and Reduce Motion.

Holding Shift over a message opens `MessageActionWheel`: the hover bar's actions (`MessageQuickAction.available`) in a ring centred at the pointer. A ring around the pointer fills first (0.4 s), and any key ends it, so Shift for a capital letter stays with the composer; within two seconds of typing it does not start at all. Letting go performs the chosen one; the middle, a point far outside and Escape do nothing. It stays away together with another modifier, on system messages, and in a call where Shift is held to talk.

Inline EmojiStore uses deterministic LRU bounds of 256 images / 8 MiB decoded pixel cost, 16 placeholder sizes and 32 registered loads. Failures can retry, duplicate requests coalesce and generation changes/teardown reject late results. Per-row disappearance cancellation remains open; see [emoji-cache.md](emoji-cache.md).

Static payload-free signposts cover consume, commits, table updates/reloads and sizing. The DEBUG stress path requires explicit mock+stress flags and a MockDiscordClient. The offline 10k fixture explicitly overrides the production timeline cap. Separate Debug test-process observations show commits 301 → 4 and full reloads 4 → 1; height calculations remain 500. See [performance.md](performance.md) for commands, raw timings and historical baseline defaults. This is not app RAM, scrolling, idle CPU or 120 Hz evidence; the harness bypasses AppSession (`consume=0`). Chunked buffering, rendered-window checks and broader resource ownership remain open.

## B7/B8 integration boundary

The committed B7 core/FFI foundation provides local per-guild channel listings with provenance and coalesced `ChannelsChanged`. `list_received` is not proof of completeness or permission visibility; see [channel-ffi.md](channel-ffi.md). The Swift adapter uses usable received gateway listings, falls back to REST for insufficient data, and rereads scoped invalidations. Reset preserves selections absent from a partial listing. See [channel-navigation.md](channel-navigation.md). Swift consumes narrow user, presence and known private-channel deltas; member-list correlation remains unfinished. The Rust permission foundation is implemented (VIEW_CHANNEL with Allowed/Denied/Unknown, see [channel-permissions.md](channel-permissions.md)); B8 navigation applies known Denied decisions; ⌘K indexes received metadata across unvisited guilds; discovery of unprojected channels/threads remains future work. See [quick switcher](quick-switcher.md).

Channel visibility is read through the narrow current-user FFI map and applied in Swift to sidebar/thread selection, switcher and search resolution. Only Denied is excluded. Unknown/missing decisions retain existing behavior; raw fallback inventories remain separate from filtered display arrays. Scoped changes refresh decisions; Reset clears them. See [channel-visibility-swift.md](channel-visibility-swift.md).

Both gateway listings and REST channel responses carry the age restriction flag. Swift applies it to the selected channel view, onboarding previews and incoming speech. [Age-restricted channels](age-restricted-channels.md)

Message context navigation uses a generation-protected around snapshot in ChannelTimeline, separate from the latest window; the composer is disabled in context mode, unrelated live upserts are excluded, and Return to latest reconciles current history. A jump then fills the window in both directions; see [message-window filling](#message-window-filling-2026-11-18). Search and pins share this path. See [message-jump.md](message-jump.md). Media downloads use a per-transfer owned bounded chunk delegate; see [media-streaming.md](media-streaming.md). PaneCord opts into narrow account deltas; other consumers retain broad invalidation, and member, guild, settings, supplemental, unrecognized and mixed broad batches use the broad refresh path. See [account-deltas-consumption.md](account-deltas-consumption.md).


## Read-state foundations

The bounded Rust projection consumes READY channel read states and MESSAGE_ACK, with missing entries treated as unknown. The explicit HTTP acknowledgement primitive sends only when called. The FFI and Swift adapter now provide conservative unread indicators for cached channels with known latest and acknowledged IDs. Missing data remains unknown; automatic acknowledgement uses active-window and visible-bottom guards, while local mention automations remain unimplemented. See [unread integration](unread-integration.md). See [read-state projection](read-state-projection.md) and [HTTP acknowledgement](read-ack-http.md).

## Reaction actions and build identity

Normal own-reaction add/remove is wired through encoded HTTP endpoints, typed FFI and timeline actions. Counts remain gateway/history-authoritative; pending chips and the chat status indicate in-flight work. See [reactions](reactions.md). Application bundles now embed Git revision, modified state and configuration; About reads those values and reports unknown metadata rather than inferring a revision. See [build identity](build-identity.md).

### Incoming typing and known-user profiles

`TypingState` carries coalesced per-user start/stop updates and a local open-channel generation. Swift rejects stale generations and asynchronous name lookups, expires pulses using a monotonic clock, and clears state on selection/reset/logout. Only MESSAGE_CREATE stops an author; edits do not. This local boundary cannot identify an old wire event dispatched after reopening because the server supplies no subscription nonce. See [typing](typing.md). Avatar buttons present only already-known user/member metadata; see [profiles](user-profile.md).

### Archived thread pages

`ArchivedThreadPageView` preserves ordered channels, optional archive timestamps and `has_more`. Public archives use timestamp cursors; joined private archives use snowflake IDs. The Swift presentation-owned `ThreadListModel` rejects stale page responses, deduplicates rows and bounds retention to 500. Pagination is explicit and stops on missing/repeated cursors. Existing guarded thread navigation is shared with active threads. See [archive contract](archived-threads-http.md).

### Relationship and voice foundations

`pc-account.relationships_snapshot()` returns a bounded relationship projection joined to known users/presence without cloning unrelated guild state. The read is exposed through typed FFI and the Home Friends surface; explicit single-target mutations and DM opening are wired through FFI and Swift. Swift rejects stale snapshot reads on reset/logout and refreshes on account/user invalidation. See [relationships](relationships-projection.md).

`pc-voice` is a standalone pure effect-producing coordinator, included in workspace tests but unused by `pc-ffi` and Swift. Its synthetic DAVE-ready input is an assertion seam, not encryption. Socket-instance epochs and DAVE readiness-loss transitions are modeled offline. A driver, actual DAVE negotiation/rekeying, UDP/AEAD and audio remain required. See [voice coordinator](voice-state-machine.md).

### Relationship HTTP actions

The authenticated HTTP client exposes single-target request/accept/remove/block and DM-open primitives. The caller supplies its known user ID for local self-target validation; this does not verify identity against the token. Acceptance requires a projected incoming request. Mutations return no synthetic local relationship state, and ambiguous transport errors are not retried. FFI obtains the authenticated own ID, validates incoming acceptance and exposes explicit operations to Swift. See [contract](relationship-http.md).

`pc_voice::wire` adds bounded, redacted-error JSON v8 decoding and typed effect encoding. The future driver must preserve socket epochs, dispatch order and UDP port metadata, and supply supported DAVE versions. Transport keys use fixed-size bytes without Unicode conversion. No wire event asserts DAVE/media readiness. See [wire contract](voice-wire.md).

`pc_voice::packet` provides bounded discovery framing and separates clear RTP-size associated-data parsing from full authenticated plaintext RTP parsing. The driver still owns sockets, peer validation, nonces, AEAD, replay handling and media. Fourteen offline voice tests cover the coordinator, JSON codec and packet boundaries; no live voice interoperability is established. See [packet contract](voice-packets.md).

`pc_voice::aead` wraps RustCrypto transport AEAD with an owned non-wrapping sender counter and per-sender bounded replay receiver. Failed authentication or invalid plaintext RTP cannot advance the replay window. A driver must preserve the sender across resume and never reuse its key through a new sender. DAVE is a separate layer. Wire nonce conventions remain explicitly documented assumptions until live interoperability is established; see [AEAD contract](voice-aead.md).

`native/PaneCordDave` is an independent Swift/C lifecycle wrapper around the pinned official libdave C API. The build script uses ignored build-local dependencies and a static archive; app packages do not link it yet. Session calls are serialized, returned key-package buffers copied/freed, and upstream process-global logging suppressed. Offline Swift tests exercise group negotiation and experimental internal Opus sender/receiver wrappers with retained ratchets and conservative epoch invalidation; voice integration remains unimplemented. See [native adapter](libdave-native.md).

HTTP-opened DM records join the account projection behind a READY barrier and epoch/shutdown check before emitting private-channel invalidation. Typed-response missing optional fields are omitted during projection so cached recipient profiles survive. Swift bounds action status, preserves gateway-authoritative relationship types and rejects stale navigation/completion. [Action contract](friends-actions.md).

`pc_voice::driver` currently contains endpoint/discovery/DAVE-envelope boundaries, not the session loop. Endpoint parsing rejects untrusted hosts and control characters; discovery enforces peer/SSRC, full send, a 10-second local timeout and a 16-foreign-datagram bound. DAVE Debug exposes only length. Paused-time/flood fixtures verify the bounds. See [driver status](voice-driver.md).

The standalone `PaneCordAudio` package links pinned libopus 1.6.1 and owns bounded 48 kHz stereo codecs; three real-codec tests use synthetic PCM without devices. `PaneCordDave` exposes bounded signaling/result operations, with offline Swift group/media wrapper tests; integration and live interoperability remain unverified; the standalone package now selects the verified OpenSSL 3.5.9 replacement. Neither standalone package is linked by the app.

`pc_voice::session::SocketSession` owns a socket epoch and independent bounded send/receive workers. Drop closes/aborts; explicit shutdown joins. It is a transport pump with tagged effects and typed/redacted inbound events, not the coordinator/gateway/native-media composition. Five scripted tests cover blocked I/O, epoch checks, backpressure, timeout, malformed frames and Drop. See [transport ownership](voice-session.md).

`pc_voice::control::Control` composes machine deadlines/effects with SocketSession and bounded commands/events, including mode/version policy, tagged discovery, binary sequence delivery, ACK/resume and DAVE-loss control. Event saturation is terminal; the future owner must leave main-gateway voice state on error/drop even if no final event can be delivered. AEAD/real-DAVE/media remain external. See [control contract](voice-control.md).

The standalone DAVE package now points to the supported build; the nine upstream C API peer/media tests and three Swift lifecycle/signaling tests pass against it. A separate Swift test now exercises negotiation and Opus media, tamper rejection, and epoch/reset invalidation. `run_with_voice_commands` provides a compatible optional gateway entry point with explicit coalesced opcode4 commands, no implicit replay and a five-second write-ack deadline. Control-to-FFI/gateway routing remains to be connected.


## November 14 integration boundaries
Poll data now crosses model/cache/FFI and Swift message/forward presentation. Missing and explicit-null results retain separate wire semantics; snapshot tickets fence late REST updates and reset. The view is read-only; vote-event projection and mutations remain absent. See [poll contract](polls.md).

Thread mutation HTTP helpers use the shared cancellation/rate-limit gates with a dedicated no-replay policy on 429. Existing operations retain their prior policy. FFI and UI thread actions remain unconnected. See [thread actions](thread-actions.md).

`pc_voice::media` is an independent UDP RTP-size AEAD owner with fixed generation/key epoch, 32-frame queues, at most 64 SSRC receivers and per-receiver replay windows. It authenticates before delivery and fails closed on receive overflow, crypto exhaustion or send failure. Explicit shutdown returns bounded send/receive key history for fresh-key replacement; WebSocket resume must preserve the existing session. Control, DAVE/Opus and device readiness must be composed by a future owner before app integration. See [voice progress](voice-integration-progress.md).


`pc_voice::owner::TransportOwner` consumes ordered Control events to own discovery, configured UDP media, generation/key fencing and readiness suspension. It preserves nonce/replay state across resume and native-DAVE readiness loss. It returns discovery/native assertion commands and terminal fault aborts for an outer session task; the actual native adapter, gateway routing and devices are still caller boundaries. See [voice lifecycle scope](voice-integration-progress.md).


Explicit thread membership actions cross HTTP/FFI/Core/Mock and the thread-list menu. Swift preserves wire thread kind, checks parent/guild/current selection, bounds per-selection action state and fences completion by reset/selection. HTTP acceptance triggers a list refresh without inventing a joined flag. Other thread mutations remain HTTP-only. [Contract](thread-actions.md).

`PaneCordDave` locally depends on `PaneCordAudio` and exposes role-specific `VoiceSender`/`VoiceReceiver` owning codec state and retained DAVE media. One public sender is reserved per session generation; native signaling invalidates old handles. Synthetic two-peer PCM roundtrips are tested. No native device or Rust/FFI composition is implied. [Pipeline contract](native-voice-pipeline.md).


Thread rename and archive/unarchive now share the explicit action pipeline with membership. Wire/channel and archive-list metadata preserve optional `archived` through AccountChannel/Core/Swift; unknown status disables archive mutation. AppModel fences results by session and selection and refreshes lists instead of inventing state. Create/lock remain HTTP-only. [Thread contract](thread-actions.md).

The standalone native audio package now has a bounded single-stream jitter selector and fixed 20 ms Opus PLC. Native VoiceReceiver serializes both DAVE-authenticated decoding and PLC against session generation changes under the same lock order. The selector accepts only caller-authenticated payloads and does not establish identity or Control readiness. Transport scheduling and device composition remain absent. [Jitter boundary](voice-jitter-buffer.md).

Message-origin thread creation now crosses HTTP/FFI/Core/Mock into the context-menu name sheet. It uses a currently loaded sent source in a confirmed text/announcement parent, suppresses duplicate pending/confirmed creation and fences late results by session, selection and source lifetime. Returned server context is validated. Opening is separate and no implicit membership mutation is made. [Creation boundary](thread-create-ffi.md).

Native `VoiceStreamAdapter` serializes one SSRC/epoch jitter buffer and receiver. Insert/wait validate native DAVE generation; playout dispatches packet decoding or guarded PLC, and crypto failures propagate rather than becoming concealed audio. The external owner must still authenticate transport and SSRC, schedule ticks and enforce Control readiness. [Adapter contract](voice-jitter-buffer.md).


### Application voice runtime (2026-11-14)

The application now uses `pc_voice::runtime::VoiceRuntime`, backed by Songbird 0.6.1, rather than the standalone `Control`/`TransportOwner` prototypes described above. Songbird owns the voice WebSocket, UDP, transport encryption, DAVE via davey, and Opus. The prior native libdave wrapper remains a separately tested package; it is not also applied to the live Songbird media stream.

`PaneClient` coordinates explicit main-gateway voice state commands and its own state/server dispatches. Commands use a bounded FIFO with atomic leave/join batches; reconnect discards queued intents, resets media, and requires explicit rejoin. Gateway projection must be ready before joining a known type-2 channel. Session generation fences PCM, pending connection results, logout and reset. Main-gateway credentials never cross into the audio adapter.

Swift `VoiceController` owns permission, call ticket, bounded capture stream and playback task. `VoiceAudioEngine` converts capture to 48 kHz stereo Int16, 20 ms frames and uses a bounded playback queue. FFI receives mixed speaker frames per tick. Native audio starts only on explicit Join after permission and transport readiness. Stop/reset removes the tap and detaches playback. The bundle declares microphone usage and ships the additional voice dependency notices; core builds use the existing pinned static Opus archive. Offline tests do not establish real Discord interoperability, microphone quality, echo cancellation, or route-change recovery.

Device selection is applied to the audio units rather than to a separate engine. `VoiceDeviceSettings` persists the input and output CoreAudio UID, both volumes, the input mode and the push-to-talk key in `UserDefaults` under `PaneCord.voiceDevices`; `VoiceAudioEngine.apply` sets `kAudioOutputUnitProperty_CurrentDevice` on the input and output audio units and the node volumes, and `VoiceController` re-applies a saved change to the running engine through `.voiceDeviceSettingsChanged`. A failed switch keeps the previous device and reports through the existing voice error path. Push-to-talk is enforced: `PushToTalkGate` forwards a captured buffer when the mode is voice activity or the key is held, `PushToTalkKeyMonitor` installs a global and a local `NSEvent` monitor for the configured modifier or single character, and `VoiceController` applies the mode on start and on change, closes the gate when a call ends and re-applies the saved selection when the device list changes. Without accessibility trust only in-app key events are observed, and the controller says so through the voice error path. See [push-to-talk and device recovery](#push-to-talk-and-device-recovery-2026-11-18).

### Basic account actions (2026-11-17)

`pc-http` now exposes typing, pin/unpin, forwarding, invite lookup/join, guild leave, profile fetch, group DM lifecycle, member fetch/search/modify, kick/ban/unban, and channel edit/create/delete. Every call uses the existing authenticated, rate-limited client and the no-replay policy for ambiguous mutations. `pc-ffi` projects the results into typed records, updates the account projection for group DMs and channels, and emits `PrivateChannelsChanged`, `ChannelsChanged` or `GuildListInvalidated`. `pc-account` consumes `CHANNEL_RECIPIENT_ADD`/`CHANNEL_RECIPIENT_REMOVE` so recipient changes are visible without a full refresh.

Swift wires outgoing typing, pin/unpin, forwarding, full profile cards, group DM create/rename/leave, invite join, server leave, member search, channel edit/create/delete and the member moderation primitives. See [basic actions](basic-actions.md). Offline tests do not establish live-account interoperability.

Presence updates use gateway opcode 3 through a coalescing `watch` input owned by the gateway task; the latest value is sent after READY and after reconnect. Swift exposes online/idle/dnd/invisible and a custom-status sheet. Known read-state mention counts now feed channel, DM and guild badges. Composer drafts are bounded per channel (200 channels, 4 000 characters), persisted in `UserDefaults`, restored on channel switch and cleared only on explicit sign-out. Typing failures trigger a 60-second global backoff instead of retrying per keystroke.

Full guild member synchronization uses a one-slot opcode-8 request input in the gateway, re-sent after READY and reconnect. `pc-account` merges `GUILD_MEMBERS_CHUNK` members and presences, fences chunks by nonce, tracks chunk completion and bounds one guild to 10 000 members. `PaneClient.request_guild_members` starts a fresh nonce; `guild_members` reports `partial = false` only after all chunks arrive and no truncation occurred. `MembersChanged { guild, complete }` refreshes the Swift inspector. The opcode-37 first-100 window remains the fallback while chunks are pending.

`pc-markdown` now provides a bounded Discord markdown AST and `plain_text()`. Notification previews use it; the Swift message renderer still uses its own minimal parser.

### Profile and account settings writes (2026-11-17)

`pc-http::modify_current_user` sends `PATCH /users/@me` with only the supplied fields — `username`, `global_name`, `avatar` as a base64 data URI, or an explicit `null` avatar when `clear_avatar` is set — and returns the updated user. A username is 2–32 characters of `a-z`, digits, `.` and `_`; a display name is 1–32 printable characters; an avatar must be a `data:image/…;base64,` URI; an avatar together with `clear_avatar` is `Error::InvalidImage` and an empty call is `Error::InvalidProfile`.

`pc-http::modify_user_settings` takes a `UserSettingsPatch` and sends `PATCH /users/@me/settings` with only the supplied keys: `status`, `custom_status` (`text` and `emoji_name`, or an explicit `null`), `theme`, `locale`, `message_display_compact`, `inline_attachment_media`, `render_embeds`, `gif_auto_play` and `animate_emoji`. A custom status is at most 128 characters and may contain `\n` but no other control character, an emoji name is at most 64 characters, clearing and setting a custom status in one call is rejected, and an empty patch is `Error::InvalidProfile`. The body is built once and reused, so the caller folds exactly what it sent.

`pc-ffi` exposes `modify_current_user(username, global_name, avatar, clear_avatar)` returning the projected `AccountUser` and `modify_user_settings(patch)` returning nothing. Each applies the result to the account projection (`USER_UPDATE` and `USER_SETTINGS_UPDATE`) and pushes `Change::AccountInvalidated`; a projection miss does not fail the write. `pin_message` and `unpin_message` sit next to `channel_pins`, reject a zero ID with `CoreError::InvalidState` before touching the transport and delegate to the existing `set_message_pin` path; the Swift client still calls `set_message_pin`.

`StickerView` gained `description` (optional) and `tags`, filled from the guild sticker model; the message-sticker projector reports `None` and an empty string because `StickerItem` has neither field.

Swift `AppModel.updateProfile` replaces `currentUser` with the returned projection and `AppModel.updateAccountSettings` re-reads `currentUser()` after the write; both surface failures through `accountSettingsError`. Settings → **My Account** exposes the profile and status fields plus a **Preferences** section for theme, locale, compact messages, inline attachment media, embeds, GIF autoplay and animated emoji, and Settings → **Voice & Video** the device, volume and input-mode fields. `AppModel.userSettings` reads `AccountProjection.settings`, and `AppModel.setUserSettings` writes through `modify_user_settings` and then re-reads the projection, falling back to merging the patch locally when the read returns nothing. See [basic actions](basic-actions.md). Offline tests do not establish live-account interoperability, and no UI was checked visually.

### Offline cache (2026-11-17)

`pc-cache` is a bounded SQLite store opened from `ClientConfig.cache_dir`. It keeps an opaque READY snapshot, a navigation snapshot, at most 16 recently written channels and 1 500 messages per channel (64 KiB per message). Schema version 1 is tracked with `PRAGMA user_version`; an unknown version drops the disposable tables and recreates them. The cache stores a SHA-256 token hash, never the token.

`PaneClient::new` restores the account and navigation snapshots before network work. `start(token)` clears the cache when the token hash changes. `channel_messages` falls back to the cached newest page only on transport failure. Swift installs the model immediately when a cached navigation user exists and keeps the gateway connecting in the background; a later READY resets and refreshes the projection. Explicit sign-out clears the cache.

### Emoji and stickers (2026-11-17)

`pc-http` adds `guild_emojis` (`GET /guilds/{id}/emojis`), `guild_stickers` (`GET /guilds/{id}/stickers`, dropping unavailable entries) and `send_sticker` (`POST /channels/{id}/messages` with `sticker_ids` and no content). `pc-model::GuildEmoji::token()` owns the `<:name:id>` / `<a:name:id>` wire format, and `pc-ffi` exposes `GuildEmojiView` with the token and a CDN URL that is `None` for unavailable emoji.

`EmojiPickerModel` loads one guild's emoji and stickers concurrently, caches the last 8 guilds, cancels the previous load on a guild switch and drops a late result for another guild. `ComposerInput.insert` replaces the selection or appends when the stored caret is stale, and refuses an insertion past Discord's 2 000-character limit. `ChannelTimeline.sendSticker` commits an optimistic sticker message and `retry(nonce:)` replays a failed sticker as a sticker rather than an empty message.

### Composer autocomplete (2026-11-17)

`ComposerAutocomplete.token(in:caret:)` scans backwards from the caret in UTF-16 units and returns a token only when the sigil (`@` or `#`) opens a word, the query stays under 32 units and no second sigil appears. `suggestions(for:members:channels:)` ranks prefix matches before substring matches, excludes categories, labels threads with a `Thread` subtitle and caps the list at 8 entries. `ComposerAutocompleteModel` keeps the highlighted row across narrowing updates and `accept` returns the replacement text plus the range to overwrite.

`ComposerInput.replace(_:with:)` performs the UTF-16 replacement, enforces the 2 000-character limit and moves the caret; `insert` delegates to it. `ChatView` owns the list: `onChange` of the text and caret refreshes it, Up/Down move the highlight, Tab always accepts, and Return accepts only while the list is visible so an empty query still sends the message. `AppModel.mentionableChannels` merges guild channels with loaded threads because the thread store stays private, and `AppModel.mentionableRoles` exposes the guild role list that `loadRoles` fetches once per guild through `service.guildRoles` (the core projects it from READY, so no extra HTTP call is needed). Roles share the `@` list and insert `<@&id>`; a `:` token offers server emoji from `EmojiPickerModel`, loaded only when that token appears, and inserts `<:name:id>` or `<a:name:id>`.

### Mention inbox (2026-11-17)

`MentionInboxStore` keeps the newest 100 mentions as `MentionInboxEntry` rows ordered by message ID descending, so a snowflake orders them chronologically. `record` accepts only `mentionsMe` non-DM events from the existing `notification_event` funnel and ignores a message ID it already holds; `backfill` adds mentions from a loaded timeline as read rows so history never inflates the badge. `markRead(channel:)` runs from `AppModel.selectChannel`, `markAllRead` clears the badge without dropping rows, and `dismiss`/`clear` remove rows. Rows persist as JSON under `PaneCordMentionInboxV1` in `UserDefaults`, disabled when `persistsAppearance` is false so tests never touch the real defaults, and cleared on sign-out. `MentionInboxView` is a toolbar popover that opens the channel and jumps to the message; the toolbar button carries a `MentionBadge` with the unread count.

### Member timeout (2026-11-17)

`pc-http::timeout_guild_member` sends `PATCH /guilds/{guild}/members/{user}` with `communication_disabled_until` as ISO 8601, or an explicit `null` to clear it; an empty or oversized deadline is rejected locally as `Error::InvalidTimeout`. `pc-ffi` exposes `timeout_guild_member` and returns the projected `MemberView`, whose new `timeout_until` field is filled from the member response. The gateway member projection does not carry the field, so a directory member reports `None` even while timed out. `CoreDiscordClient` parses both ISO forms (with and without fractional seconds) into `Member.timeoutUntil`, `AppModel.timeoutMember` refreshes the directory after the call, and the member context menu offers 60 s to 4 weeks plus **Remove Timeout**.

### Guild ban list (2026-11-17)

`pc-http::guild_bans` reads `GET /guilds/{guild}/bans` with a 1–1000 limit and an optional `before` user ID, rejecting a zero cursor as `Error::InvalidId`. `pc-ffi` exposes `guild_bans` returning `GuildBanView { user, reason }`, and `CoreDiscordClient.guildBans` projects it into `GuildBan`. `BannedMembersView` pages 100 rows at a time, appends only unseen user IDs, and unbans one row at a time through `AppModel.unbanMember`, which removes the row on success and surfaces `memberLoadError` otherwise.

### Guild audit log (2026-11-17)

`pc-http::guild_audit_log` reads `GET /guilds/{guild}/audit-logs` with a 1–100 limit and an optional `before` entry ID, rejecting a zero cursor as `Error::InvalidId`. The response projects `audit_log_entries` into `AuditLogEntry { id, action_type, user_id, target_id, reason, changes, options }` and keeps the referenced `users` alongside it, so the viewer can resolve actors and user targets without a second request. `pc-ffi` exposes `guild_audit_log` returning `AuditLogPageView { entries, users }`, and `CoreDiscordClient.guildAuditLog` maps it into `AuditLogPage`. `AuditLogEntry.timestamp` is derived from the entry snowflake rather than a wire field, because Discord does not send one. `AuditLogView` pages 100 entries at a time with the last entry ID as the cursor, appends only unseen IDs, and names actions through a curated table with an `Action N` fallback. The per-field diff and the options object are projected too; see [audit log change diffs](#audit-log-change-diffs-2026-11-18).

### Channel slowmode (2026-11-17)

`rate_limit_per_user` is now projected end to end. `pc_model::Channel` carries it as a `u32` defaulting to zero, `pc_account::GuildChannel` keeps it as an `Option<u64>` filled from `CHANNEL_CREATE`/`CHANNEL_UPDATE`, and `pc-ffi` exposes it twice: `AccountChannel.slowmode` for the REST channel list and `ProjectedGuildChannel.rate_limit_per_user` for the gateway navigation listing. `CoreDiscordClient` maps both into `Channel.slowmode`. `ChannelEditView` offers Discord's accepted cooldowns and sends the field only when it changed, because `edit_channel` rejects anything above 21 600 seconds as `Error::InvalidChannelSettings`. `AppModel.editChannel` merges the PATCH response into the local projection so the new value is visible before the gateway echo, and `AppModel.noteSent` records a per-channel deadline after a successful send. The composer disables the send button while a cooldown is active and shows a one-second countdown through `TimelineView`; the deadline clears itself with a sleeping task, so no timer is retained. Edits are never gated, and the cooldown is advisory because Discord enforces it server-side.

### Message moderation (2026-11-17)

`pc_account::permissions` previously computed the full permission bitfield but exposed only `VIEW_CHANNEL`. The evaluator is now `permission_bits`, returning the final bitfield or `None` when the projection is incomplete, and `channel_permission(guild, channel, user, bit)` maps it to `Allowed`/`Denied`/`Unknown`. `ADMINISTRATOR` and guild ownership short-circuit to all bits set. `AccountState::guild_manageable_channels` lists the channels where the current user holds `MANAGE_MESSAGES`, omitting any channel whose projection is incomplete so an unknown never reads as granted. `pc-ffi` exposes `guild_manageable_channels`, `CoreDiscordClient.manageableChannels` returns a `Set`, and `AppModel.canModerateMessages(in:)` answers from the per-guild set. `MessageRowView` shows **Delete Message** for another member's message only when that returns true, and `ChannelTimeline.moderateDelete` skips the author check because the server decides whether the permission applies. The confirmation names the author instead of saying "this message".

### Unicode emoji shortcodes (2026-11-17)

`UnicodeEmoji` holds a curated shortcode-to-character table and ranks a `:query` by prefix then substring, sorting each group by name because dictionary order is unstable. `ComposerAutocomplete` merges those entries after the server emoji, so a server emoji always outranks a unicode shortcode with the same prefix. `ComposerSuggestion` gained an optional `preview` character, which the suggestion list renders instead of an SF Symbol; the inserted text is the literal character rather than a token, so the message needs no client-side rendering. The table is curated rather than Discord's full set, and an unknown name produces no suggestion instead of a wrong glyph.

### Voice moderation (2026-11-17)

`pc-http::set_member_voice_state` sends `PATCH /guilds/{guild}/members/{user}` with only the supplied `mute`/`deaf` flags and returns the member response. A call with both flags `None` is rejected as `Error::InvalidChannelSettings` before any request, so the route never receives an empty body. `pc-ffi` exposes `set_member_voice_state(guild, user, mute, deaf)` returning the projected `MemberView` through the same `project_fetched_member` path as `timeout_guild_member`. `CoreDiscordClient` and `MockDiscordClient` implement the service method, `AppModel.setMemberVoiceState` refreshes the directory after the call, and the member context menu's **Voice** submenu applies both flags behind a confirmation and removes them without one, disabled for the current user. `MemberView` and the app's `Member` carry the server mute and deafen flags, so the menu shows the current state and disables the action already applied; see [member voice-state flags](#member-voice-state-flags-2026-11-17).

### Channel mute config (2026-11-17)

`pc_http::ChannelMuteConfig { selected_time_window, end_time }` is a request-only record. `update_channel_notifications` gained `mute_config`, `suppress_everyone` and `suppress_roles` alongside the existing level and `muted` fields, and still rejects a call with no fields as `Error::InvalidChannelSettings`. An `end_time` that is empty or contains control characters is rejected locally; `None` clears the window while keeping the override. `pc-ffi` mirrors the record as a UniFFI `ChannelMuteConfig` and maps it field for field. `pc_account::ChannelNotificationSettings` parses `mute_config`, `suppress_everyone` and `suppress_roles` back, and `CoreDiscordClient.updateChannelNotifications` maps the window both ways, parsing `end_time` with the existing ISO 8601 helper so a malformed timestamp becomes `nil` instead of throwing. `ChannelNotificationsView` keeps its state in an `@Observable ChannelNotificationsModel` that owns loading, saving, the error and the retry counter, so the duration list is testable without the view. The model sends `now + seconds` as `end_time` for a chosen duration and a zero window with no end time for the indefinite option; the server-default reset unmutes the channel with a zero window because the core cannot send an explicit null `mute_config`.

### Unread divider (2026-11-17)

`MessageListPlan.unreadDividerIndex(items:lastRead:hasUnread:)` returns the index of the first message newer than the channel's last-read message. It returns `nil` when the channel has no unread, the marker is unknown, or the marker is not in the loaded window, because the divider could not then be placed truthfully. `AppModel.lastReadID(for:)` returns the acknowledged marker for a known channel and `nil` otherwise, and `ChatView` passes it with the channel's unread flag; before that the inputs were never supplied, so the divider was computed and drawn but could not appear in the running app. `readStates` is not observed, so the accessor is read during a render that `applyReadStates()` already triggers through the channel arrays. `MessageListView` draws the divider inside the first unread row instead of inserting a row of its own, so row identity, cached heights and the scroll anchor are untouched; `HeightKey` gained a `divider` flag and only the rows that gained or lost the divider are remeasured. `UnreadDividerTests` covers placement, the day-boundary case and the `nil` cases. The rendering itself has not been checked visually.

### Guild roles (2026-11-17)

`pc-http` adds `create_guild_role`, `modify_guild_role`, `delete_guild_role` and `modify_guild_role_positions` over `POST /guilds/{id}/roles`, `PATCH`/`DELETE /guilds/{id}/roles/{role}` and `PATCH /guilds/{id}/roles`. A name is capped at 100 characters with no control characters, a colour at `0xFF_FFFF`, a modify call with no fields is `Error::InvalidChannelSettings` and an empty position list is `Error::InvalidRolePositions`. `pc-ffi` exposes the four methods plus `GuildRoleView { id, name, color, hoist, position, permissions, mentionable, managed }` and `GuildRolePosition { id, position }`.

`Role` gained `isMentionable` and `isManaged`, `DiscordClientService` gained the four mutations with throwing defaults, and `CoreDiscordClient` maps `GuildRoleView` with colour 0 becoming `nil`. `RolesView` opens from the server menu's **Roles…** and lists roles highest position first with `@everyone` pinned last; it creates from a name, renames inline, recolours from a fixed nine-entry palette, toggles hoist and mentionable, deletes behind a confirmation and moves a role one step by swapping positions with its neighbour. Managed roles are read-only, and `@everyone` keeps its name, position and existence but can be recoloured. In the real client the list comes from the READY projection, which carries hoist, mentionable and managed, so those badges and the managed read-only state are visible from the first load. `RoleManagementTests` covers the mock round-trip; the sheet has not been checked visually.

### Guild emoji (2026-11-17)

`pc-http` adds `create_guild_emoji`, `modify_guild_emoji` and `delete_guild_emoji` over `POST /guilds/{id}/emojis` and `PATCH`/`DELETE /guilds/{id}/emojis/{emoji}`. A name is 2–32 ASCII alphanumerics or underscores, `image` is a non-empty base64 data URI, a role allow-list rejects a zero ID and a modify call with no fields is `Error::InvalidChannelSettings`. `pc-ffi` exposes the three methods returning the existing `GuildEmojiView`. `DiscordClientService` gained the matching mutations with throwing defaults, and `EmojiManagementView` opens from the server menu's **Emoji…** and lists the guild's emoji. `EmojiUpload` checks the file extension and size before reading, so an unsupported or oversized file never reaches the service, and turns PNG, JPEG or GIF up to 256 KB into a base64 data URI. The sheet calls `model.service` directly rather than caching through `AppModel`, and keeps its own error state. The sheet has not been checked visually.

### Guild voice-state projection (2026-11-17)

`pc_account::VoiceState` holds one user's voice presence: `user_id`, an optional `channel_id`, `guild_id`, `session_id`, and the optional `mute`, `deaf`, `self_mute`, `self_deaf` and `suppress` flags. `AccountSnapshot.voice_states` is a map keyed by user id rather than by channel, because a user occupies at most one voice channel. READY nests the states under each guild and `VOICE_STATE_UPDATE` carries them at the top level; both go through the same merge, which fills only the fields the payload supplies. A payload with a null `channel_id` removes the entry instead of keeping a half-empty record, and a malformed payload is ignored.

`AccountSnapshot::voice_states(channel_id)` filters the map by channel and returns the entries ordered by user id. `pc-ffi` projects that into `VoiceStateView { user_id, channel_id, guild_id, session_id, mute, deaf, self_mute, self_deaf, suppress }` plus the `speaking` and `speaking_soundboard` flags described under [voice speaking state](#voice-speaking-state-2026-11-18), and exposes `voice_states(guild, channel)`, which additionally filters by guild so a channel ID from another guild cannot leak participants. `MemberView` gained `mute` and `deaf` from the member payload, `None` when it omits them.

The Swift path is `DiscordClientService.voiceParticipants(guild:channel:)` returning `VoiceParticipant { user, muted, deafened, selfMuted, selfDeafened, suppressed, speaking, speakingSoundboard }`; `CoreDiscordClient` maps the FFI record with an unreported flag reading as `false`. `VoiceController` owns the list: it refreshes on join, on leave, on a one-second timer while the call is live and on demand, fences the result by call ticket and channel, and keeps the previous list when the refresh throws, without setting a connection error. `VoiceConnectionPanel` renders one row per participant with an icon per flag, a speaking ring on the name and a soundboard icon, and resolves names through the member directory with a known-user fallback.

### Member voice-state flags (2026-11-17)

`MemberView.mute`/`deaf` reach the app as `Member.isServerMuted`/`isServerDeafened`, defaulting to `false` when the payload omits them. The member row shows an icon for each, and the **Voice** submenu disables **Server Mute** while the member is muted and **Server Deafen** while deafened, so the menu reflects the state it applies. `MockDiscordClient` layers the last applied state over the immutable world and keeps the previous flag when a call supplies only one, matching the core, which sends only the supplied flags.

### Guild stickers (2026-11-17)

`pc-http` adds `create_guild_sticker`, `modify_guild_sticker` and `delete_guild_sticker` over `POST /guilds/{id}/stickers` and `PATCH`/`DELETE /guilds/{id}/stickers/{sticker}`. A name is 2–30 characters, a description at most 100, tags one emoji or one `:shortcode:` of at most 32 characters, `image` a non-empty base64 data URI, and a modify call with no fields is `Error::InvalidChannelSettings`. `pc-ffi` exposes the three methods returning the existing `StickerView`, and `DiscordClientService` gained the matching mutations with throwing defaults.

`StickerManagementView` opens from the server menu's **Stickers…** and lists the guild's stickers. `StickerUpload` checks the file extension and size before reading, so an unsupported or oversized file never reaches the service, and turns PNG, APNG or GIF up to 512 KB into a base64 data URI. `StickerDraft` validates the name and tags locally, editing covers name, description and tags inline, and deletion asks for a confirmation. `StickerManagementTests` covers the mock round-trip; the sheet has not been checked visually.

### AutoModeration rules (2026-11-18)

`pc_model::AutoModRule` carries the rule id, an optional guild and creator, `event_type` (1 message send, 2 member update), `trigger_type` (1 keyword, 3 spam, 4 keyword preset, 5 mention spam, 6 member profile), `AutoModTriggerMetadata` (keyword filter, regex patterns, presets, allow list and mention total limit), a list of `AutoModAction` with an optional `AutoModActionMetadata` (channel, duration, custom message), `enabled` and the exempt role and channel lists. Every optional field defaults, so a minimal payload parses.

`pc-http` adds `automod_rules` (`GET /guilds/{guild}/auto-moderation/rules`), `create_automod_rule` (`POST` on the same route), `modify_automod_rule` (`PATCH .../rules/{rule}` with only the supplied `enabled` and `name`) and `delete_automod_rule` (`DELETE .../rules/{rule}`). A zero guild or rule id is `Error::InvalidId`, a name that is empty, longer than 100 characters or contains a control character is `Error::InvalidName`, and a modify call with neither field is `Error::InvalidChannelSettings`, all before any request.

`create_automod_rule` takes the guild, name, `event_type`, `trigger_type`, the keyword filter, regex patterns, presets, allow list, mention limit, the block/alert/timeout flags with their channel and duration, the exempt role and channel lists and `enabled`. Validation runs before the transport: the guild, alert channel and every exempt id must be non-zero; the name uses the shared rule; `event_type` must be 1..=2 and `trigger_type` 1..=6; a keyword rule needs at least one keyword or regex pattern and a mention-spam rule a mention limit of 1..=100; a keyword is at most 60 characters, a regex pattern 260 and an allow-list entry 60; a timeout must be 60–2 419 200 seconds; and a call with no block, alert and timeout is `Error::InvalidChannelSettings`. Trigger-metadata keys are inserted only when supplied, so an empty list is omitted rather than sent as `[]`, and the actions array is assembled from the three flags in block, alert, timeout order.

`pc-ffi` exposes the four calls returning `AutoModRuleView { id, guild_id, name, creator_id, event_type, trigger_type, trigger_metadata, actions, enabled, exempt_roles, exempt_channels }` with the nested trigger, action and action-metadata records.

`DiscordClientService` gained `automodRules(guild:)`, `createAutoModRule(_:guild:)`, `modifyAutomodRule(guild:rule:enabled:name:)` and `deleteAutomodRule(guild:rule:)` with throwing defaults, and `CoreDiscordClient` maps the FFI record into the app's `AutoModRule`, which keeps the trigger and event kinds as enums with an `unknown` case so an unrecognised rule still lists, and builds the summary line from the keyword count, the mention limit, the action titles and the exemption counts. `AppModel` caches the list per guild in `autoModRulesByGuild`, resolves the owning guild from the rule id for a mutation, folds each confirmed response back into the cache and surfaces failures through `autoModError`, which the next success clears. `AutoModerationView` opens from the server menu's **AutoMod…** and lists one row per rule with the toggle, the inline rename and the delete behind a confirmation; **New Rule…** opens `AutoModRuleForm`, which builds an `AutoModRuleDraft` and calls `createAutoModRule`. `AutoModerationTests` covers the mock round-trip, the cache, the error path and the summary, and `AutoModCreationTests` the draft limits, the create round-trip and the form; the sheet has not been checked visually.

### Guild scheduled events (2026-11-18)

`pc_model::ScheduledEvent` carries the id, optional guild, channel and creator, name, optional description, optional ISO-8601 start and end times, `privacy_level`, `status` (1 scheduled, 2 active, 3 completed, 4 cancelled), `entity_type` (1 stage instance, 2 voice, 3 external), optional `ScheduledEventMetadata { location }`, an optional `user_count` and an optional image.

`pc-http` adds `guild_scheduled_events`, `create_guild_scheduled_event`, `modify_guild_scheduled_event`, `delete_guild_scheduled_event` and `guild_scheduled_event_users` over `/guilds/{guild}/scheduled-events`, with the interested-users list reading `?limit=100&with_member=false`. Validation runs before any request: a zero guild, event or channel id is `Error::InvalidId`; the name uses the shared 1–100 character control-free rule; a description is at most 1 000 characters and may contain `\n` but no other control character; `entity_type` must be 1..=3 and `status` 1..=4; the start time must have the `YYYY-MM-DDTHH:MM:SS` shape with an optional fractional part and an optional `Z` or `±HH:MM` offset, and only the shape is checked because Discord owns the calendar; an end time earlier than the start is rejected; a stage or voice event requires a channel and an external event forbids one and requires a non-empty location; and a modify call with no fields is `Error::InvalidChannelSettings`. Creation always sends `privacy_level: 2`.

`pc-ffi` exposes all five calls, with the four event calls returning `ScheduledEventView` and the interested-users call returning `AccountUser` records.

Creation and modification also carry an optional base64 cover image, validated with the shared avatar data-URI rule; a modify can clear it with `clear_image`, which writes `"image": null`, and supplying both forms is `Error::InvalidImage`.

`DiscordClientService` gained the five methods with throwing defaults, and `CoreDiscordClient` maps the record into the app's `ScheduledEvent`. `AppModel` caches the events per guild in `scheduledEventsByGuild`, resolves the owning guild from the event id for a mutation, folds each confirmed response back into the cache and surfaces failures through `scheduledEventError`. `ScheduledEventsView` opens from the server menu's **Events…** and lists one row per event with its status, start time, place and interested count; an inline editor creates and edits the name, description, start, optional end, entity type, channel or location, and a delete asks for a confirmation. The sheet has not been checked visually, and nothing here was verified against a live account.

### Pin cache and pin UI (2026-11-18)

`AppModel` keeps `pinnedMessageIDs` as a per-channel set and `pinError` as the last failure, cleared by the next success. `refreshPins(channel:)` re-reads `channel_pins`, records the ids and applies them to the timeline; `setPinned(_:pinned:)` writes through `set_message_pin` and then either re-reads the authoritative list when the channel already had a cache entry or folds the confirmed id into the cache and the timeline when it did not.

`MessageRowView`'s context menu offers **Pin Message** or **Unpin Message** from `message.pinned`, gated on `canPin`, which `ChatView` binds to `AppModel.canModerateMessages(in:)` — the same `MANAGE_MESSAGES` check that guards deleting another member's message. `PinnedMessagesView` unpins a row in place: it marks the row busy, calls `setPinned(_:pinned: false)` and removes the row only once the service confirms, showing `pinError` in the sheet otherwise. `MockDiscordClient` layers a per-channel pinned-id set over the seeded history and rejects unknown or zero ids. `PinActionsTests` covers the mock round-trip, the cache, the error path and the protocol default; the menu and sheet have not been checked visually.

### Audit log change diffs (2026-11-18)

`pc_http::AuditLogEntry` keeps the `changes` array and the `options` object that the wire payload carries. `AuditLogChange { key, old_value, new_value }` keeps both sides optional, because a create has no old value and a delete no new value. A custom `audit_log_changes` deserialiser drops an element that carries no `key`, so one malformed change cannot fail the whole page.

`pc-ffi` projects them into `AuditLogChangeView { key, old_value, new_value }` and a text `options` field. One helper, `audit_log_value_text`, renders every JSON value: a string loses its quotes, a number or boolean keeps its literal form, an array or object keeps its compact JSON, and `null` becomes `None`.

`AuditLogView` draws each change under its entry as `label: old → new`, with the old value struck through in red and the new value in green; a missing side renders as an em dash. `changeLabel` maps the well-known keys (`name`, `color`, `permissions`, `hoist`, `mentionable`, `topic`, `nsfw`, `bitrate`, `user_limit`, `slowmode_seconds`, `$add`, `$remove`) and keeps the raw key otherwise. The options object renders as one truncated caption line under the diff.

`MockDiscordClient` seeds a colour change, a channel rename, a role add, a role remove and a bulk delete that carries options, so the viewer has a created, a removed and a two-sided change to render. `AuditLogDiffTests` covers the seeds, the core projection of both sides and of options, the entry without changes, the label table and the raw-key fallback. The viewer has not been checked visually, and nothing here was verified against a live account.

### Guild welcome screen (2026-11-18)

`pc_model::WelcomeScreen` carries an optional guild id, an optional description and a list of `WelcomeChannel { channel_id, description, emoji_id, emoji_name }`. `pc-http` adds `guild_welcome_screen` (`GET /guilds/{guild}/welcome-screen`) and `modify_guild_welcome_screen` (`PATCH` on the same route). Validation runs before the transport: a zero guild or channel id is `Error::InvalidId`, a description over 140 characters or containing a control character other than `\n` is `Error::InvalidName`, a channel description over 42 characters or containing any control character is `Error::InvalidName`, more than five channels or a repeated channel id is `Error::InvalidChannelSettings`. The body carries only the supplied description, the channel list and `enabled`, so an empty description with no channels disables the screen. A guild without a screen returns an empty one rather than an error.

`pc-ffi` exposes both calls returning `WelcomeScreenView { guild_id, description, welcome_channels }` with `WelcomeChannelView { channel_id, description, emoji_id, emoji_name }`.

`DiscordClientService` gained `welcomeScreen(guild:)` and `modifyWelcomeScreen(guild:description:channels:enabled:)` with throwing defaults, and `CoreDiscordClient` maps the record into the app's `WelcomeScreen`, projecting an unattributed screen onto guild zero instead of failing the read. The app's `WelcomeScreen` carries the limits as `WelcomeScreen.Limits` and a `validationFailure` that mirrors the core's checks in the same order — the 140-character description, the five-channel limit, then each channel's id, its 42-character description and uniqueness — so the sheet and `AppModel` both refuse a screen the core would reject and an invalid update never reaches the network.

`WelcomeScreenView` opens from the server menu's **Welcome Screen…** with a welcome-message field, up to five channel rows (a channel picker over the guild's messageable channels in sidebar order, a description field and an emoji name), an enable toggle and a character counter per field. A row with no channel chosen is reported before the core's own checks, because the draft drops it and the user would otherwise save a screen missing that row. `AppModel` caches the screen per guild in `welcomeScreensByGuild` and surfaces failures through `welcomeScreenError`, which the next success clears. The core reports no `enabled` flag, so `WelcomeScreen.isEnabled` is derived from the content: a screen disabled while keeping its description reads back as enabled. `MockDiscordClient` seeds a screen for the first guild only and layers a save over it, storing a disabled screen empty so a read reflects the toggle. `WelcomeScreenTests` covers the seeds, the round-trip, the limits, the duplicate rejection, the derived enable flag and the error path; the sheet has not been checked visually.

### Stage instances (2026-11-18)

`pc_model::StageInstance` carries the id, optional guild and channel ids, the topic, `privacy_level` (1 live, 2 scheduled to end), `discoverable_disabled` and an optional `guild_scheduled_event_id`. `pc-http` adds `stage_instance` (`GET /stage-instances/{channel}`), `create_stage_instance` (`POST /stage-instances`), `modify_stage_instance` (`PATCH /stage-instances/{channel}`) and `delete_stage_instance` (`DELETE /stage-instances/{channel}`).

A 404 on the read maps to `Ok(None)`, because a stage channel without a live instance is the normal case rather than an error. A zero channel id is `Error::InvalidId`, a topic that is empty, longer than 120 characters or contains a control character is `Error::InvalidName`, a privacy level outside 1..=2 is `Error::InvalidChannelSettings`, and a modify call with no fields is `Error::InvalidChannelSettings`, all before any request.

`pc-ffi` exposes all four calls, with the read returning `Option<StageInstanceView>` and the other three returning `StageInstanceView { id, guild_id, channel_id, topic, privacy_level, discoverable_disabled, guild_scheduled_event_id }`.

`DiscordClientService` gained `stageInstance(channel:)`, `startStage(channel:topic:privacyLevel:sendStartNotification:)`, `modifyStage(channel:topic:privacyLevel:)` and `endStage(channel:)` with throwing defaults, and `CoreDiscordClient` maps the record into the app's `StageInstance`, which carries the topic limit and a `validationFailure` mirroring the core's 1–120 character control-free rule. `AppModel` caches the live instance per channel in `stageInstances`, refuses a topic the core would reject before the network, and surfaces failures through `stageError`. `StagePanel` is a `safeAreaInset` above the chat whenever the selected channel is a stage channel: it shows the live topic and a privacy badge with **Edit Topic** and **End Stage** behind a confirmation, or a start form with a topic field and character counter, a privacy picker and a notify toggle. There is no separate stage audio pipeline: stage audio uses the existing voice path, and `PaneClient.join_voice` validates the channel against the navigation snapshot with `matches!(kind, 2 | 13)`, so a stage channel opens the same call a guild voice channel does. Offline tests cover the wire contract, the 404 mapping, the create and modify bodies, the delete route, the validation and the accepted channel kinds; the panel has not been checked visually, and nothing was verified against a live account.

### Browsable unicode emoji picker (2026-11-18)

`UnicodeEmoji` gained a browsable catalogue next to the shortcode table. `Category` has eight cases — smileys and people, animals and nature, food and drink, activities, travel and places, objects, symbols, flags — each with a title and an SF Symbol for the strip. `Entry { character, name, keywords }` is one cell; every character is a single grapheme cluster, so a cell draws one glyph and an insertion adds one character to the draft. `catalogue` is the ordered list of `Section { category, entries }`, `entries(in:)` returns one category and `search(_:)` filters the whole catalogue by shortcode substring or keyword substring, case-insensitively, returning everything for an empty query.

`EmojiPickerView` gained a `Scope` of either the guild's custom emoji or one unicode category, a horizontal category strip above the grid and one search field. The guild's custom emoji are the leading category, and a search spans both them and the unicode catalogue; a category button clears the query. Selecting a unicode emoji calls `onUnicodeEmoji`, which `ChatView` routes through `ComposerInput.insert`, so the character lands at the caret exactly like a custom emoji token and the message needs no client-side rendering. The catalogue is curated rather than Discord's full set, and an unknown name still produces no suggestion instead of a wrong glyph. `UnicodeEmojiCatalogueTests` covers the absence of duplicate characters and shortcodes, the keyword and grapheme invariants, the category grouping and the prefix, substring, keyword and case-insensitive searches; the picker has not been checked visually.

### Soundboard (2026-11-18)

`pc_model::SoundboardSound` carries the id, an optional guild id, the name, an optional `volume`, optional `emoji_id` and `emoji_name`, `available` and an optional `user_id`. `pc-http` adds `default_soundboard_sounds` (`GET /soundboard-default-sounds`), `guild_soundboard_sounds` (`GET /guilds/{guild}/soundboard-sounds`), `create_guild_soundboard_sound` (`POST` on the guild route), `modify_guild_soundboard_sound` (`PATCH .../soundboard-sounds/{sound}`), `delete_guild_soundboard_sound` (`DELETE` on the same route) and `send_soundboard_sound` (`POST /channels/{channel}/send-soundboard-sound` with `sound_id`).

Validation runs before any request. A zero guild, sound or channel id is `Error::InvalidId`; a name that is empty, longer than 32 characters or contains a control character is `Error::InvalidName`; an audio payload that does not start with `data:audio/`, has an empty subtype or lacks `;base64,` is the new `Error::InvalidAudio`, which exists so audio does not reuse `InvalidImage`; a volume outside 0.0..=1.0 is `Error::InvalidChannelSettings`; an emoji name over 64 characters is `Error::InvalidName`; and a modify call with no fields is `Error::InvalidChannelSettings`.

`pc-ffi` exposes all six calls returning `SoundboardSoundView { id, guild_id, name, volume, emoji_id, emoji_name, available, user_id }`. The view drops the `Eq` derive the other view records carry because `volume` is an `f64`, matching `AttachmentView`.

`DiscordClientService` gained the six methods with throwing defaults, and `CoreDiscordClient` maps the record into the app's `SoundboardSound`, which treats a missing guild id as one of Discord's defaults and a missing volume as full volume. `MockDiscordClient` seeds deterministic default and guild sounds, marks the third guild sound unavailable, layers create/modify/delete over the seeded world and records the last accepted play, rejecting an unavailable sound the way the core would.

`SoundboardPicker` sits in the connected-voice panel and draws the default sounds followed by the guild's own as a grid; an unavailable sound stays visible, disabled and dimmed, and a play failure appears inline from `soundboardError`. `SoundboardManagementView` opens from the server menu's **Soundboard…** and lists only the guild's sounds with their volume and emoji, edits name, volume and emoji inline, deletes behind a confirmation and uploads a file. `SoundboardUpload` accepts MP3 and OGG up to 512 KB, checks the extension and size before reading, so a rejected file never reaches the service, and builds the `data:audio/mpeg;base64,` or `data:audio/ogg;base64,` URI. `AppModel` caches the defaults and each guild's sounds in `defaultSoundboardSounds` and `soundboardSoundsByGuild`, folds create, modify and delete into that cache and surfaces failures through `soundboardError`, which the next success clears. The app's name validation requires 2–32 characters, so it is stricter than the core's non-empty 32-character cap. Playing a sound is the send request only; the app does not play it locally. `SoundboardTests` covers the seeds, the round-trip, the last play, the unavailable and unknown rejections, the file checks, the cache, the error path and the core projection; the grid and the sheet have not been checked visually, and nothing here was verified against a live account.

### Application commands (2026-11-18)

`pc_model::ApplicationCommand` carries the id, optional application and guild ids, name, description, `kind` (1 chat input, 2 user context, 3 message context) mapped to the wire field `type`, a list of `CommandOption`, `integration_types` and `contexts`. `CommandOption` carries name, description, `kind` (3 string through 11 attachment), `required`, nested options and `CommandChoice { name, value }`. Every optional or collection field defaults, so a minimal payload parses.

`pc-http` adds `global_application_commands` (`GET /applications/{application}/commands`), `guild_application_commands` (`GET /applications/{application}/guilds/{guild}/commands`) and `invoke_application_command` (`POST /interactions`). The invocation body is a type-2 interaction: `application_id`, `channel_id`, `guild_id` only when a guild is supplied, and `data` with the command id, `type: 1` and the options array. A zero application, channel or command id is `Error::InvalidId`, a zero guild id is the same error, and an options value that is not an array is `Error::InvalidChannelSettings`, all before the transport. The call returns the raw response body, which the caller would render or ignore depending on the response type.

`pc-ffi` exposes the three calls, projecting `ApplicationCommandView`, `CommandOptionView` and `CommandChoiceView`; a choice value is rendered as text, so a string loses its quotes and a number or boolean keeps its literal form. `invoke_application_command` takes the options as a JSON string because uniffi has no JSON type, and returns the response body as compact JSON; an unparseable string maps to `CoreError::InvalidState`.

`DiscordClientService` gained `applicationCommands(guild:)` and `invokeApplicationCommand(_:guild:channel:options:)` with throwing defaults, and `CoreDiscordClient` merges the guild and global lists per application, de-duplicates by id and sorts by name. `applicationIDs` reads `AccountProjection.applicationIds`, which `pc-account` fills from READY and from the application-command gateway events, dropping a zero or unparseable id; the list is empty only until the gateway has named an application, which is a normal state rather than a failed load.

The composer entry point is `SlashCommandAutocomplete`, a pure synchronous helper like `ComposerAutocomplete`. `token(in:caret:)` returns a token only when the slash opens the buffer and the caret stays inside the first word, so a slash mid-message never opens the list; `suggestions(for:commands:)` keeps chat-input commands only, puts prefix matches before substring matches and caps the result at eight. `SlashCommandModel` owns the visible list, the highlighted row — preserved across a narrowing query — and the UTF-16 range the accepted `/name ` replaces. `SlashCommandChoice.of` picks `.form` when the command has required options and `.invoke` otherwise. `SlashCommandForm` builds one `Field` per required option, with a choice list as a picker, a boolean as a toggle and everything else as text, and `values()` returns the option values in declaration order. `ChatView` inserts the command text and then either presents `SlashCommandFormView` or invokes the command and clears the composer on success. `AppModel` caches the list per guild in `applicationCommandsByGuild` and surfaces failures through `commandError`, which the next success clears.

The interaction response body is classified by `InteractionResponse.parse` and rendered as a notice above the composer; see [interaction responses](#interaction-responses-2026-11-18). `MockDiscordClient` seeds two chat-input commands, records the last accepted invocation and rejects an unknown command or a missing required option. `SlashCommandTests` covers the token, the filtering, the form fields, the options JSON, the mock round-trip, the cache and the error path; the list and the form have not been checked visually, and nothing here was verified against a live account.

### Rich Presence (2026-11-18)

`pc_account::Activity` kept only kind, name, state and details, so images, elapsed time, party size, buttons and the stream URL were dropped at parse time. It now carries `url`, `emoji`, `assets`, `timestamps`, `party` and `buttons`, parsed tolerantly: a sub-object that is not an object leaves the field absent instead of failing the activity, a button missing its label or url is skipped, and `epoch_millis` accepts a numeric string as well as a number.

`pc-ffi` mirrors the five sub-records as `ActivityEmojiView`, `ActivityAssetsView`, `ActivityTimestampsView`, `ActivityPartyView` and `ActivityButtonView`, and adds `ActivityView` to `AccountUser` as `activity_views`. The existing `activities: Vec<String>` rendering is unchanged and both lists are built from the same filter, so they stay index-aligned.

`CoreDiscordClient.richActivities` maps the views into the app's `RichActivity`, excluding kind 4 so a custom status keeps its plain status line, and keeps only an http or https URL with a host for the stream, the assets and each button. `UserProfileView` draws each activity as a `RichActivityBlock`: the large image through `MediaImage` with the emoji or a placeholder as fallback, the name, `details`, `state`, the party line as `2 of 5`, a ticking timer — a one-second `TimelineView` for a running activity, `… left` or `Ended` when it also carries an end — and the buttons as `Link`s under `ExternalURLRouter`. The small image and its text are carried but not drawn. `plainActivities` drops the one-line summaries a block already covers, so a playing activity is not drawn twice. `MemberRow` shows the first activity's name as a truncated secondary line. `MockDiscordClient` seeds one full activity and one bare one. `RichPresenceTests` covers the projection of every field, the custom-status exclusion, the empty optionals, the placeholder fallback, the timer text, the party line, the summary and the seeds; the card and the row have not been checked visually, and nothing here was verified against a live account.

### Voice speaking state (2026-11-18)

`pc_account::VoiceState` gained `speaking` and `speaking_soundboard`, filled from the gateway's `SPEAKING` event: bit 0 of the bitfield sets the microphone flag, bit 1 the soundboard flag, and a zero payload clears both. The event carries no channel, so it only refreshes an existing record and never creates one. A voice state update that moves a user to another channel clears both flags, because a stale indicator on a user who left is wrong, and leaving voice drops the entry with the flags. `VoiceStateView` carries both fields.

### Voice region (2026-11-18)

`pc_voice::voice_region(endpoint)` turns the endpoint the gateway hands over into the region it names: the first host label with its trailing digits removed, so `croatia1234.discord.gg` is `croatia` and `us-east1234.discord.gg` is `us-east`. A scheme, a port and a path are tolerated, and a label that is all digits or an empty host names no region rather than an empty string.

`VoiceCoordinator` derives it in the `VOICE_SERVER_UPDATE` arm, so it is known as soon as the handshake arrives rather than only once the socket connects, and `clear` drops it with the rest of the call. `VoiceSnapshot` carries it as `region: Option<String>`; `VoiceSessionState` and `VoiceController` mirror it, and `stop()` resets it to nil. `VoiceConnectionPanel` appends it to the status line as `Region: croatia` when the call is active and the region is known. The derivation and the handshake are covered by tests; the panel has not been checked visually, and nothing here was verified against a live account.

The app reads them: `VoiceParticipant` carries `speaking` and `speakingSoundboard`, projected from `VoiceStateView` through a static mapper. `VoiceConnectionPanel` rings a speaking participant's name in the accent colour and marks a soundboard sound with its own accent icon; both indicators are drawn outside the row's bounds, so a row keeps its height as people start and stop talking. `VoiceController` polls the roster once a second while a call is live so the indicator follows the gateway, and cancels that timer in `stop()`. The `pc-account` tests cover the bit mapping, the zero payload, the event for a user without a voice state, the payload without a user id, the channel move and the leave; nothing here was verified against a live account, and the panel has not been checked visually.

### Announcement channels (2026-11-18)

`pc_model::FollowedChannel { channel_id, webhook_id }` is the follow record. `pc-http` adds `crosspost_message` (`POST /channels/{channel}/messages/{message}/crosspost`, no body) and `follow_announcement_channel` (`POST /channels/{channel}/followers` with `webhook_channel_id` as a string). A zero channel or message id is `Error::InvalidId`, and following a channel into itself is `Error::InvalidChannelSettings`, both before the transport.

`pc-ffi` exposes `crosspost_message` returning the projected `MessageView` and `follow_announcement_channel` returning `FollowedChannelView { channel_id, webhook_id }`.

`DiscordClientService` gained `crosspostMessage(channel:message:)` and `followAnnouncementChannel(channel:webhookChannel:)` with throwing defaults, and `CoreDiscordClient` maps both. The app's `Message` gained `MessageFlags.crossposted` (bit 0) and `isCrossposted`. `AppModel.crosspostMessage` rejects a zero message or channel id, folds the confirmed row into its timeline through `receive` and surfaces failures through `announcementError`, which the next success clears; `followAnnouncementChannel` rejects a zero id and a self-follow the same way and records the result in `followedChannels`, keyed by source channel. `MockDiscordClient` sets the flag on the seeded row and records the follow.

`ChatView` binds `canPublish` to the selected channel being an announcement channel plus `canModerateMessages(in:)`, so the **Publish** entry appears only there and is disabled once the message carries the flag. The channel header pill's context menu offers **Follow…** under the same permission, opening `FollowAnnouncementView`, which lists the guild's text channels in sidebar order with the source channel excluded and reports `announcementError` inline. `AnnouncementTests` covers the mock round-trip, the rejections, the timeline fold, the follow record, the error path and the protocol defaults; the menu and the sheet have not been checked visually, and nothing here was verified against a live account.

### Message-window filling (2026-11-18)

`pc-http` gained `messages_after(channel, after, limit)`, which requests `?after=` and returns oldest first, and `messages_around` now validates the channel, the cursor and the 1–100 limit instead of clamping the limit, so a bad cursor fails before the transport. `pc-ffi` exposes `channel_messages_after` and `channel_messages_around` through the existing message snapshot and projector.

`DiscordClientService` gained `messages(channel:after:limit:)` and `messages(channel:around:limit:)` with throwing defaults, alongside the existing `messagesAround(channel:message:limit:)`. `ChannelTimeline` gained `isLoadingNewer`, `loadNewer()` and `mergeWindow(_:)`. `open(target:)` keeps the loaded window when the target is already a sent row and focuses it, otherwise it runs the existing `jump(to:)` around page and stops if the target did not arrive; it then calls `fillWindow(around:)`, which loads the newer page when the target ends the window and the older page when it starts it. `loadNewer` is coalesced like `loadOlder`, respects the retained-row limit and merges through `mergeWindow`, which reuses the existing merge path: a page older than the window prepends, a newer one appends, duplicates are dropped and the visible row keeps its anchor through the matching `TimelineChange`. `openSearchResult` now calls `open(target:)` instead of `jump(to:)`. Context stays read-only, because sending is still gated on `contextTarget == nil`. `MessageWindowTests` covers forward paging, the around clamp, prepend and append without duplicates, an out-of-order page, a repeated page, the three jump placements and the two failure paths; native scrolling has not been checked manually.

### Guild discovery (2026-11-18)

`pc_http::GuildDiscovery` carries the guild id, an optional primary category, the keywords, `emoji_discoverable` and the custom-browse fields (enabled flag, description, two colours, banner and an emoji with its id, name and animated flag). `DiscoveryCategory { id, name, is_primary }` is one listing, and `DiscoveryGuild` carries the id, name, icon hash, description, member and presence counts, the verified and partnered flags and an optional primary category.

`pc-http` adds four reads: `guild_discovery` (`GET /guilds/{guild}/discovery`, where a 404 maps to `Ok(None)` because a guild that is not listed is the normal case), `guild_discovery_categories` (`GET /guilds/{guild}/discovery/categories`), `discovery_guilds` (`GET /discovery/guilds?category_id=…` with an optional `offset` and a limit of 1–24) and `guild_discovery_valid` (`GET /guilds/{guild}/discovery/valid-terminal`, which reads a boolean body). A zero guild or category id is `Error::InvalidId` and a limit outside 1..=24 is `Error::InvalidChannelSettings`, both before the transport.

`pc-ffi` exposes the four calls as `guild_discovery`, `guild_discovery_categories`, `discovery_guilds` and `guild_discovery_valid`, projecting `GuildDiscoveryView`, `DiscoveryCategoryView` and `DiscoveryGuildView`.

`DiscordClientService` gained the four methods with throwing defaults, and `CoreDiscordClient` maps the records into the app's `GuildDiscovery`, `DiscoveryCategory` and `DiscoveryGuild`. `AppModel` caches the metadata in `guildDiscoveryByGuild`, the eligibility flag in `guildDiscoveryEligibility`, the categories in `discoveryCategoriesByGuild` and each category's page in `discoveryGuildsByCategory`, and surfaces failures through `discoveryError`. `discoveryGuilds(for:)` reads the first page at the 24-row page size and marks a category exhausted when the page comes back short; `loadMoreDiscoveryGuilds(for:)` appends the next page at the recorded offset, drops ids it already holds and ends the list on a short page; `discoveryHasMore(_:)` answers false for a category that was never read.

`DiscoveryBrowserView` opens from the server menu's **Discovery…**. It reads the guild's own metadata and its categories on every open, shows a Listed/Not listed badge with the eligibility badge, the custom-browse description and the keywords, then a category column on the left and the selected category's guilds on the right with a **Load More** button while `discoveryHasMore` is true. A category with no rows, a failed read and a guild that is listed nowhere each have their own message, and a failure offers **Try Again**. `GuildDiscoveryTests` covers the wire contracts, the 404 mapping, the validation, the projection, the paging and the exhaustion; the sheet has not been checked visually, and nothing here was verified against a live account.

### Per-user voice audio (2026-11-18)

`pc_voice::runtime::VoiceRuntime` splits one playout tick into per-speaker frames whose samples sum to the mixed frame, and `pc-ffi` exposes `receive_voice_pcm_per_user(generation)` returning `VoiceUserPcmFrame { generation, user_id, samples }`. The SSRC-to-user map is learned from the gateway's `SPEAKING` payload for the current call, and a frame whose SSRC is unknown is dropped rather than attributed to a guess. The call returns an empty list under the same conditions that make `receive_voice_pcm` return `None`: a stale generation, no target, a recorded error, deafened, or a disconnected or failed runtime.

The app does not consume it yet. `VoiceController` still reads only the mixed stream through `receive_voice_pcm`, so there is no per-user volume control and no per-speaker playback path. The core tests cover the split summing to the mix and a stale generation returning nothing; nothing here was verified against a live call.

### Push-to-talk and device recovery (2026-11-18)

`PushToTalkGate { mode, held }` decides whether a captured buffer is forwarded: voice activity always forwards, push to talk forwards only while the key is held, and `PushToTalkGate.closed` drops capture regardless of mode so a held key cannot leak into the next call. `VoiceAudioEngine` stores the gate in an atomic flag that the capture tap reads without locking or allocating, and `start()` resets it.

`PushToTalkKeyMonitor` maps the stored key name to a modifier (`Control`, `Option`, `Command`, `Shift`) or a single character, installs a global and a local `NSEvent` monitor for the matching event mask, and reports the held state through a callback. An unrecognised name keeps the gate closed and returns a note; a missing global monitor returns a note that the key only responds while PaneCord is in front, because global events need accessibility trust.

`VoiceController` applies the saved mode on start and on `.voiceDeviceSettingsChanged`: leaving push to talk stops the monitors and opens the gate for voice activity, and entering it starts the monitors for the configured key. A level change alone leaves the monitors in place. `stop()` closes the gate and stops the monitors. A device that disappears falls back to the system default through `VoiceAudioEngine.apply`, which keeps the previous device and returns a message on failure, and a hot-plug observer re-applies the saved selection mid-call. `PushToTalkTests` and `VoiceControllerTests` cover the gate, the key mapping and the controller transitions; the key, the accessibility prompt and real device removal were not exercised.

### Interaction responses (2026-11-18)

`InteractionResponse.parse` classifies one `POST /interactions` callback body by its `type`: 4 and 7 are a message (with the content, the embed count and the ephemeral flag 64), 5 and 6 a deferral, 8 an autocomplete result and 9 a modal (with its title). An empty body returns `nil`; anything else, including a body that is not JSON, is `.unknown`.

`AppModel.applyInteractionResponse` renders only what the gateway will not deliver. An ephemeral message becomes an `InteractionNotice` carrying the channel, the text and the ephemeral flag, with a placeholder when the body carried only embeds; a modal becomes a notice that the command opened a form this build cannot display. A non-ephemeral message arrives through the gateway, so it is not duplicated, and a deferral, an autocomplete result or an unknown body clears the notice. `ChatView` draws the notice above the composer only in the channel the command ran in, with an eye-slash icon and an "Only you can see this" line for the ephemeral case, and `AppModel` clears it on channel change and on reset.

`InteractionResponseTests` covers the classification of every callback type, the ephemeral flag, the empty and malformed bodies and the notice mapping; the banner has not been checked visually, and nothing here was verified against a live account.

### Account preference controls (2026-11-18)

`pc_account::UserSettings` holds `theme`, `locale`, `message_display_compact`, `inline_attachment_media`, `render_embeds`, `gif_auto_play` and `animate_emoji`, each `None` until the gateway reports it. `pc-ffi` projects it as `UserSettingsView` on `AccountProjection.settings`, and `CoreDiscordClient.userSettings` maps it into the app's `UserSettings` without inventing a default for a preference the core has not reported.

`AppModel.userSettings` exposes the projection, and `AppModel.setUserSettings` writes through `modify_user_settings` and then re-reads the projection, merging the patch locally only when the read returns nothing, so a failed projection read does not discard the write.

`MyAccountPane` gained a **Preferences** section: a theme picker (dark or light), a locale field, and toggles for compact messages, inline attachment media, embeds, GIF autoplay and animated emoji, with **Save Preferences** sending the patch. The controls are seeded once from the projection, so a later projection refresh cannot overwrite an edit in progress. `AccountPreferencesTests` covers the projection mapping, the seeding and the write; the pane has not been checked visually, and nothing here was verified against a live account.
