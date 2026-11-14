# Desktop Discord feature parity

Updated 2026-11-14. This is an execution backlog, not a claim of parity. A feature is complete only when its model, transport, FFI, UI, permissions, cancellation/error handling and appropriate verification are connected. Offline tests do not establish live interoperability. Preserve account/Keychain restrictions; runtime verification is mock-only unless separately authorized.

## Current work and next gates

1. **Voice/audio:** standalone Control, DAVE/Opus, discovery and bounded AEAD UDP exist. Control-event discovery/media lifecycle and a standalone native PCM/Opus/DAVE pipeline now exist. Next: bridge the real native adapter into that owner, then FFI, capture/playback, jitter buffer, speaking/mute/deafen and UI. Preserve one nonce owner across resume; fresh keys across owner replacement.
2. **Chat:** text/replies/edits/deletes/reactions/uploads exist with offline coverage. Polls have read-only presentation; next: confirmed user-session mutation contracts and vote-event reconciliation. Complete Markdown, autocomplete, emoji/GIF/sticker picker, forwarding, bookmarks/reminders, own typing and drafts.
3. **Threads/channels/forums:** active/archive lists exist; thread-action HTTP exists. Join/leave, rename and archive/unarchive have typed context, FFI and thread-list UI with offline race tests. Message-origin creation also crosses FFI/UI with source-lifetime guards. Next: fuller membership projection, standalone/forum creation and lock/unlock. Then forum/media posts and tags, announcement workflows, channel/category editing.
4. **Unread/search/history:** existing conservative read state, ack and search/jump. Next: mention counters/inbox, fuller filters and user resolution, bidirectional context pagination, pin actions and cross-device reconciliation.
5. **Friends/DM:** existing relationships and single-target actions. Next: group DM lifecycle, message requests/spam, DM closing and calls.
6. **Notifications:** channel settings partially exist. Next: session-owned macOS notifications, click routing, privacy/DND/visibility gates, badges, sound and mute/suppression policies.
7. **Profiles/presence:** local projected profiles exist. Next: complete profile retrieval/editing, server profiles, custom status, shared servers/friends, connections and Rich Presence.
8. **Server/community:** next: explicit join/invite/create/leave flows, role/permission editing, large-guild member subscriptions, onboarding/rules/channel selection, scheduled events and discovery.
9. **Moderation:** next: timeout/kick/ban, role/nickname actions, message moderation, slowmode, voice moderation, audit log, AutoMod and reports.
10. **Video/screenshare/Stage:** next after voice lifecycle: codecs, camera/capture permissions, adaptive send/receive, ScreenCaptureKit/system audio, Go Live viewers, Stage and Soundboard.
11. **Apps/bots/Activities:** next: slash and context commands, options/autocomplete, components/modals/ephemeral responses, installation/OAuth, directory and isolated Activities hosting.
12. **Account/security:** QR login/session ownership exist. Next: profile/account/preferences, multi-account isolation, supported MFA/passkey/challenge flows, sessions/authorized apps and privacy settings. Do not request or capture credentials in logs.
13. **Premium/platform services:** represent actual server-granted Nitro/boost entitlements, purchased cosmetics and supported service flows. Local themes can be free; client changes cannot grant server entitlements, boosts or upload quotas. Shop/quests/Orbs and billing need explicit later scope and confirmed contracts.
14. **Native quality/distribution:** next: SQLite/cache window ownership, long-session performance, keyboard/VoiceOver/IME, localization, multiwindow/deep links, signing/notarization/installer/updates. Do not change established Liquid Glass values as an unrelated refactor.

## Delegation and integration

Use GPT-6.1 Terra with reasoning high as requested. Keep tasks small enough to finish a connected boundary with tests. Assign exclusive file ownership in the shared checkout; the T3 parent currently has no repository-bound worktree. The root integrates shared FFI/app changes, verifies results, updates status and commits/pushes main. Do not describe an API helper or a disabled control as a working feature. Report missing scopes and unrun checks explicitly. Do not start new agents from a child task.

Current detailed contracts: [voice](voice-integration-progress.md), [polls](polls.md), [thread actions](thread-actions.md), [existing plan](next-steps.md).
