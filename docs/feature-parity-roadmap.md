# Desktop Discord feature parity

Updated 2026-11-17. This is an execution backlog, not a claim of parity. A feature is complete only when its model, transport, FFI, UI, permissions, cancellation/error handling and appropriate verification are connected. Offline tests do not establish live interoperability. Preserve account/Keychain restrictions; runtime verification is mock-only unless separately authorized.

## Current work and next gates

1. **Voice/audio:** application guild calls now connect main gateway → FFI → vendored Songbird 0.6.1 → bounded PCM → AVAudioEngine. The local patch enforces supported DAVE negotiation and media readiness; it has four focused offline tests. Live interoperability is unverified. Next: connected participants/speaking/mute/deaf projection, device recovery, then DM calls/Stage/video/screenshare. The separate native libdave package is a test fixture, not a second layer over Songbird.
2. **Chat:** text/replies/edits/deletes/reactions/uploads and poll create/vote/change/withdraw/end are connected with offline coverage. Poll gateway invalidation triggers bounded authoritative refetch. Inline code/escaped mentions and emoji remain literal; unordered lists render bullets. Outgoing typing, pin/unpin and forwarding are now connected through HTTP/FFI/UI. Next: durable drafts, autocomplete, emoji/GIF/sticker picker, full Markdown delimiter/block behavior and live timestamps.
3. **Threads/channels/forums:** active/archive lists, join/leave, rename, archive/unarchive, message-origin creation, standalone public/private text-channel creation and explicit lock/unlock cross HTTP/FFI/Core/Mock/UI with offline coverage. Forums have active/public archive browsing, text-only post creation with required non-moderator tags and post opening. Channel edit/create/delete primitives exist in HTTP/FFI without UI. Next: complete membership/tag projection, tag editing/filtering, first-post attachments/media channels, moderator tags with permissions, announcement workflows and channel/category editing UI.
4. **Unread/search/history:** existing conservative read state, ack and search/jump. Next: mention counters/inbox, fuller filters and user resolution, bidirectional context pagination, pin actions and cross-device reconciliation.
5. **Friends/DM:** existing relationships and single-target actions. Group DM create/rename/add/remove/leave and DM closing are connected through HTTP/FFI/UI. Next: message requests/spam, group DM calls and richer recipient management.
6. **Notifications:** channel settings partially exist. Next: session-owned macOS notifications, click routing, privacy/DND/visibility gates, badges, sound and mute/suppression policies.
7. **Profiles/presence:** local projected profiles exist and full profiles are fetched on demand (bio, pronouns, mutuals, connections, server profile). Next: profile editing, custom status, shared servers/friends and Rich Presence.
8. **Server/community:** invite lookup/join and leaving a server are connected through HTTP/FFI/UI. Member search is connected; channel edit/create/delete and moderation primitives exist in the core. Next: role/permission editing, large-guild member subscriptions, onboarding/rules/channel selection, scheduled events and discovery.
9. **Moderation:** kick/ban/unban/member-modify primitives exist in HTTP/FFI without UI. Next: timeout/kick/ban UI, role/nickname actions, message moderation, slowmode, voice moderation, audit log, AutoMod and reports.
10. **Video/screenshare/Stage:** next after voice lifecycle: codecs, camera/capture permissions, adaptive send/receive, ScreenCaptureKit/system audio, Go Live viewers, Stage and Soundboard.
11. **Apps/bots/Activities:** next: slash and context commands, options/autocomplete, components/modals/ephemeral responses, installation/OAuth, directory and isolated Activities hosting.
12. **Account/security:** QR login/session ownership exist. Next: profile/account/preferences, multi-account isolation, supported MFA/passkey/challenge flows, sessions/authorized apps and privacy settings. Do not request or capture credentials in logs.
13. **Premium/platform services:** represent actual server-granted Nitro/boost entitlements, purchased cosmetics and supported service flows. Local themes can be free; client changes cannot grant server entitlements, boosts or upload quotas. Shop/quests/Orbs and billing need explicit later scope and confirmed contracts.
14. **Native quality/distribution:** next: SQLite/cache window ownership, long-session performance, keyboard/VoiceOver/IME, localization, multiwindow/deep links, signing/notarization/installer/updates. Do not change established Liquid Glass values as an unrelated refactor.

## Delegation and integration

Use GPT-6.1 Terra with reasoning high as requested. Keep tasks small enough to finish a connected boundary with tests. Assign exclusive file ownership in the shared checkout; the T3 parent currently has no repository-bound worktree. The root integrates shared FFI/app changes, verifies results, updates status and commits/pushes main. Do not describe an API helper or a disabled control as a working feature. Report missing scopes and unrun checks explicitly. Do not start new agents from a child task.

Current detailed contracts: [current voice](voice-oss-integration.md), [DAVE enforcement](songbird-dave-policy.md), [forum](forum-integration.md), [thread administration](thread-administration.md), [polls](polls.md), [thread actions](thread-actions.md), [existing plan](next-steps.md).

## Active goal and verification gates

The active goal is full functional Discord compatibility. Track each shipped slice separately as implemented/offline-tested/live-verified; no aggregate percentage is claimed. Current work: voice participants, audio recovery and outbound typing, with exclusive shared-checkout ownership. The root owns shared module declarations, generated bindings and integration.

Completion requires closing the remaining feature rows above and verifying relevant interoperability. Account/Keychain/device operations remain unauthorized under the current session constraint; their verification stays explicitly open rather than silently treated as passed. No server-side Nitro entitlement or service limit can be granted by a client implementation.
