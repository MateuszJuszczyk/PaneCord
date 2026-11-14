# Thread actions: HTTP integration contract

`pc-http/src/thread_actions.rs` implements single-target create from message, create without message, join/leave, rename, archive/unarchive and lock/unlock. It is registered in the shared `lib.rs`. Existing active and archive listing is unchanged. This is offline-tested wire code, not a claim of live account behavior.

## HTTP integration

The module is registered in `pc-http`. Thread mutations use `request_once`: rate-limit gates and cancellation remain active, but a received 429 returns `RateLimited` without replaying the mutation. Other HTTP operations retain their existing retry policy. Transport errors are not retried. An ambiguous outcome requires reconciliation before a user-initiated retry, especially for creation.

`ThreadParent` explicitly limits message-based creation to text or announcement context; the caller must resolve and validate the actual parent type. Without-message creation is intended for guild text channels, not forum/media, announcements, DMs or existing threads; the caller must validate that context. IDs must be nonzero, names 1–100 Unicode scalar values, archive duration one of 60/1440/4320/10080 minutes, slowmode 0–21600 seconds. Server validation remains authoritative, including Unicode counting, channel type, guild features and permissions. No local permission inference authorizes actions. For message creation the server chooses public versus announcement thread. For standalone creation `type` is explicit (11 public or 12 private), and `invitable` is sent only for private threads. Rename, archive and lock are individual partial PATCHes; lock does not implicitly archive. Server enforces owner/member and MANAGE_THREADS rules, including locked-thread restrictions. API responses retain optional archive state in the channel projection. Missing/null archive state stays unknown; lock metadata and other editing fields are not exposed by this action UI. Refresh the appropriate list before presenting updated server state.

Official source: [Discord Channels Resource](https://docs.discord.com/developers/resources/channel), especially Modify Channel, Start Thread from Message, Start Thread without Message, Join Thread and Leave Thread; [Threads](https://docs.discord.com/developers/topics/threads). Documentation describes the bot API; behavior with this client's account/session is not verified.

## Remaining integration and scope

Join/leave are now wired through FFI, Core/Mock and the thread-list menu. Creation and lock still need FFI, permission/context handling and UI. Rename and archive/unarchive now share the explicit action path below. Gateway membership projection and uncertain-outcome reconciliation remain incomplete. Forum/media creation needs the distinct initial-message endpoint, tags and attachments; do not send it through these routes. Server management, thread member moderation, forum management and broader moderation remain separate work. No live or account tests were run.

Integrated verification: all 41 `pc-http` tests passed, including both thread-action tests; full Rust workspace (188 tests) and strict all-target/all-feature Clippy passed with the module registered and its no-replay policy. No FFI/UI or live thread-action checks were performed.


## Explicit Join/Leave

`ThreadChannelKind` preserves the actual announcement/public/private thread type instead of treating every text-like channel as a thread. Core validates nonzero IDs and parent/guild context before calling the typed bridge; AppModel additionally checks the current selected parent and known Denied visibility. Unknown membership is not inferred from a partial list: both explicit actions are available in valid thread context, and server permissions remain authoritative. Leave asks for confirmation because private-thread access may require another invitation.

The model bounds action state to 500 rows per selection and suppresses duplicate pending requests. Completion is fenced by session/reset and selection generations. Cancellation or a stale completion cannot publish status or navigate. HTTP acceptance is displayed as acceptance, not proof of joined membership. The popover refreshes its active/archive list on success, preserving the requested tab and showing load errors separately; it performs no automatic mutation retry. Mock state supports join/leave and authoritative removal from its joined-private archive.

Tests cover FFI routes/invalid input plus 401/403/429/transport mapping, redaction and no replay; Swift covers explicit join/leave, invalid context, duplicate pending action, failure, reset/selection/cancellation races and private-archive refresh. The app suite passed 245 tests and native DAVE passed five tests. No runtime, visual or live account verification was performed.


## Rename and archive/unarchive

The thread-list menu offers an inline native text field for rename, with a 1–100 Unicode-scalar bound matching the HTTP validator. Archive/unarchive is offered only when `threadArchived` is known; unknown status is shown as unavailable. HTTP wire `thread_metadata.archived` is preserved for active channels and archive entries and projected through AccountChannel/Core into Swift. Projected gateway channel metadata also supplies this field. No authorization is inferred from archive state: the server enforces owner/permission/locked-thread restrictions.

Each edit sends exactly one partial PATCH (`name` or `archived`), shares pending/error/acceptance and session/selection fencing with join/leave, and refreshes the originating list after acceptance. Neither a renamed row nor an archive flag is changed optimistically by AppModel. Mock lists model threads moving between active and archive tabs and preserve edited names. Creation and lock/unlock remain HTTP-only.

Coverage includes partial FFI payloads, invalid input, missing versus false/true metadata, active/archive mock transitions, Unicode bounds, unknown archive state, errors without replay and reset/selection/cancellation races for all action kinds. No visual/native runtime or live account checks were performed.

Final offline gate for rename/archive integration: 194 Rust workspace tests; strict all-target/all-feature Clippy; 247 app Swift tests, then six focused action tests after final UI guards; regenerated bindings, formatting and diff whitespace checks passed. Native appearance and user-session API behavior remain unverified.
