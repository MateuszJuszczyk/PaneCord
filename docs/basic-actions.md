# Basic Discord actions

Updated 2026-11-18. This batch closes the everyday account actions that were still
missing from the Rust core. It is implemented and covered by offline tests; none of
the routes below were exercised against a live account in this batch.

## Transport (`pc-http`)

All calls use the existing authenticated, rate-limited `HttpClient` and the shared
cancellation flag. Mutations are attempted once; transport ambiguity is not retried.

| Action | Route | Validation |
|---|---|---|
| Typing | `POST /channels/{id}/typing` | non-zero channel |
| Pin / unpin | `PUT`/`DELETE /channels/{id}/pins/{message}` | non-zero IDs |
| Forward | `POST /channels/{id}/messages` with `message_reference.type = 1` | source/target IDs, nonce 1–64 bytes |
| Invite lookup | `GET /invites/{code}?with_counts=true&with_expiration=true` | code 2–64 `[A-Za-z0-9_-]` |
| Join invite | `POST /invites/{code}` | same code validation |
| Leave guild | `DELETE /users/@me/guilds/{id}` | non-zero guild |
| Profile | `GET /users/{id}/profile?with_mutual_…&guild_id=` | non-zero user/guild |
| Group DM create | `POST /users/@me/channels` with 1–9 unique recipients | no self, no zero, no duplicates |
| Group DM edit | `PATCH /channels/{id}` (`name`, `icon` data URI) | name 1–100 chars, icon `data:image/…` ≤ 256 KiB |
| Add/remove recipient | `PUT`/`DELETE /channels/{id}/recipients/{user}` | non-zero IDs |
| Leave/close conversation | `DELETE /channels/{id}` | non-zero channel |
| Member fetch | `GET /guilds/{guild}/members/{user}` | non-zero IDs |
| Member search | `GET /guilds/{guild}/members/search` | query 1–100 chars, limit 1–1000 |
| Member modify | `PATCH /guilds/{guild}/members/{user}` | nick ≤ 32 chars, roles non-zero |
| Kick | `DELETE /guilds/{guild}/members/{user}` | non-zero IDs |
| Member timeout | `PATCH /guilds/{guild}/members/{user}` (`communication_disabled_until`) | ISO 8601, 1–64 chars, no control characters |
| Ban / unban | `PUT`/`DELETE /guilds/{guild}/bans/{user}` | timeout ≤ 604 800 s |
| Ban list | `GET /guilds/{guild}/bans` | limit 1–1000, `before` non-zero |
| Channel edit | `PATCH /channels/{id}` | name, topic ≤ 4096, slowmode ≤ 21 600 |
| Channel create | `POST /guilds/{guild}/channels` | ordinary text/voice/category/announcement/forum kinds |
| Channel delete | `DELETE /channels/{id}` | non-zero channel |

Forwarding sends an empty `content` plus the type-1 reference; Discord builds the
snapshot server-side. Pins are not optimistically inserted into the pin list: the
authoritative list is re-read after a successful mutation.

## Bridge (`pc-ffi`)

New records: `InvitePreview`, `JoinedGuild`, `UserProfileView`, `MutualGuildView`,
`ConnectedAccountView`. `MessageView` now carries `pinned`; `guild_id` was already
present.

New `PaneClient` methods: `send_typing`, `set_message_pin`, `forward_message`,
`invite_preview`, `join_invite`, `leave_guild`, `user_profile`, `create_group_dm`,
`edit_group_dm`, `add_group_recipient`, `remove_group_recipient`, `leave_channel`,
`guild_member`, `search_guild_members`, `modify_guild_member`, `kick_guild_member`,
`timeout_guild_member`, `set_member_voice_state`, `ban_guild_member`,
`unban_guild_member`, `guild_bans`,
`guild_audit_log`, `guild_manageable_channels`,
`edit_channel`, `create_guild_channel`, `delete_channel`.

Group DM create/edit/leave and channel create/edit/delete update the local account
projection and emit `PrivateChannelsChanged` or `ChannelsChanged`. Recipient
add/remove emits `CHANNEL_RECIPIENT_ADD`/`CHANNEL_RECIPIENT_REMOVE` into
`pc-account`, which updates `recipient_ids` without inventing unseen profiles.
Leaving a guild applies `GUILD_DELETE` and invalidates the guild list; joining an
invite only invalidates it because the gateway `GUILD_CREATE` remains authoritative.

## App (`PaneCordKit`)

- Composer sends a typing pulse at most once per eight seconds per channel while a
  non-empty draft is being edited. Failures are silent.
- Message context menu: Pin/Unpin and Forward. Forward opens a destination picker
  built from DMs and locally projected guild channels; unvisited servers are not
  fetched in bulk.
- Avatar profile popovers load the full profile on demand (bio, pronouns, mutuals,
  connections, server nick/avatar/roles). Projected data is shown immediately.
- Home menu: New Group DM (friend multi-select). Group DM header context menu:
  rename, change or remove the group icon, and leave. The sidebar and conversation
  header show the group's icon, with participant avatars as a fallback.
- Add Server rail button opens invite lookup + join. Server menu: Leave Server with
  confirmation.
- Member inspector: debounced server-side member search; empty query returns to the
  projected list.
- Channel edit/create/delete and member moderation are exposed by the core/bridge; their
  UI is described in the later sections.

## Remaining basic gaps

Presence/status updates (gateway opcode 3), macOS notifications, mention counters
and inbox, durable drafts, mention/emoji/GIF/sticker autocomplete and pickers,
Rust markdown AST (`pc-markdown` is still empty), persistent SQLite cache, full
guild member synchronization, and live-account verification of every route above.

## Follow-up batch (2026-11-17)

Audit fixes:

- `POST /invites/{code}` is parsed as the invite object and only its nested
  `guild` is a successful guild join. A group-DM invite returns a clear
  "not a guild invite" error, and a REST CAPTCHA response is surfaced as
  `CoreError.CaptchaRequired` instead of a generic failure.
- Group DM creation requires 2–9 recipients; one recipient is a normal DM and
  is rejected before the request.
- Member search is capped at Discord's 100 results and the Swift caller fences
  late results by scope and generation.
- Ban timeouts above 604 800 seconds are rejected instead of silently clamped.
- A member timeout sends `communication_disabled_until` as ISO 8601 and clears it with
  an explicit `null`; an empty or oversized deadline is rejected locally.
- Forwarding includes `flags: 0`; channel creation accepts only ordinary
  text/voice/category/announcement/forum kinds.
- Recipient add/remove and guild leave apply projection changes only inside the
  original navigation epoch and a live session.

New:

- **Presence:** gateway opcode 3 with `online`, `idle`, `dnd`, `invisible` and a
  custom-status text. The latest value is re-sent after READY and reconnect.
  The user panel exposes a status menu and a custom-status sheet.
- **Mention counters:** known read-state mention counts now drive channel, DM
  and guild badges instead of being forced to zero.
- **Durable drafts:** per-channel composer drafts are bounded to 200 channels and
  4 000 characters, persisted in `UserDefaults`, restored on channel switch and
  cleared on sign-out. Typing calls back off globally for 60 seconds after a
  failure instead of retrying on every keystroke.

Still open: macOS notifications (needs a core event for messages outside the open
channel), full member synchronization, Rust markdown AST, SQLite cache, and UI for
channel management/moderation.

## Native notifications (2026-11-17)

`pc-store::Change::Notification` carries a bounded event for every incoming
`MESSAGE_CREATE` that is not authored by the current user: channel, message,
optional guild, author ID/name, a 200-character control-free content preview,
`mentions_me` and `is_dm`. The hub keeps at most 64 pending notifications.

Swift maps the event to `IncomingNotification` and `NotificationService` applies
the policy: desktop notifications must be enabled, the message must be a DM or a
mention, and the currently selected channel is suppressed while the app is
active. The body is spoiler-redacted. Clicking a notification opens the channel
and jumps to the message. Settings → Notifications exposes the enable switch.
Authorization is requested once after login; tests without an app bundle skip
the system notification center.

## Full guild member synchronization (2026-11-17)

`pc-gateway` owns a one-slot, latest-request-wins opcode-8 input. The request is
sent after READY and re-sent after reconnect. `pc-account` merges
`GUILD_MEMBERS_CHUNK` members and presences, tracks `chunk_index`/`chunk_count`
per nonce, ignores chunks from an older nonce, and marks the sync complete only
when every chunk arrived. Guild deletion clears the sync state.

`PaneClient.request_guild_members(guild)` creates a fresh nonce, marks the
account sync as requested and sends the gateway request. `guild_members` reports
`partial = false` only after completion; the inspector falls back to the opcode-37
first-100 window while chunks are still arriving. `MembersChanged { guild,
complete }` refreshes the inspector on completion. Limits: one guild request at a
time, no chunk payload over the gateway's normal size bound, and members are
retained in the existing bounded account projection.

## Rust markdown AST (2026-11-17)

`pc-markdown` now parses Discord message markdown into a bounded AST:
paragraphs, headings, blockquotes, unordered/ordered lists, fenced code blocks,
horizontal rules, inline code, bold/italic/underline/strikethrough, spoilers,
links, bare URLs, escapes, user/role/channel mentions, custom emoji and
timestamps. Input is capped at 32 KiB, inline nesting at 16 and blockquote
nesting at 4; malformed or unclosed constructs remain literal. `plain_text()`
flattens the AST and redacts spoilers to `[spoiler]`.

The notification preview now uses `plain_text()`, so markdown markers are
stripped and spoilers do not leak. The Swift message renderer still uses its
existing minimal parser; replacing it with the Rust AST is the next rendering
step.

## Moderation and channel management UI (2026-11-17)

Member rows expose a context menu with **Change Nickname…**, **Timeout** (60 s to 4
weeks, plus **Remove Timeout**), **Kick Member** and **Ban Member**; all of them are
disabled for the current user and kick/ban require a native confirmation. The nickname
sheet clears the server nickname when saved empty. A timed-out member shows the deadline
under the name, but only right after the action: the gateway member projection does not
carry `communication_disabled_until`, so a reloaded directory reports no timeout.

Channel rows expose **Edit Channel…** and **Delete Channel** with confirmation.
The server menu and category headers expose **Create Channel…**; the sheet
supports text, announcement, forum, voice and category kinds plus a category
parent. Editing covers name, topic, NSFW and slowmode. The core/FFI enforce
permissions and reject invalid changes; the sheet only validates local shape.

Slowmode is projected from `rate_limit_per_user` through the REST channel
response, the gateway channel projection and `AccountChannel.slowmode`. The edit
sheet offers Discord's accepted cooldowns (off, 5 s to 6 h) and sends the field
only when it changed. After a successful send the composer starts a local
cooldown, disables the send button and shows a one-second countdown; the entry
clears itself at the deadline. Discord enforces the cooldown server-side, so this
only keeps the composer honest. Editing an existing message is never gated.

Message moderation: the message menu offers **Delete Message** for another
member's message when the current user holds `MANAGE_MESSAGES` in that channel.
The core evaluates the bit from the projected roles and channel overwrites and
returns the manageable channel IDs; a channel whose permission projection is
incomplete is omitted rather than assumed granted, so the action stays hidden
instead of failing. The confirmation names the author, and the delete goes
through `ChannelTimeline.moderateDelete`, which skips the author check because
the server decides whether the permission applies.

The server menu also opens **Banned Members…**, which pages `GET /guilds/{guild}/bans`
100 at a time with the last user ID as the cursor and unbans one row at a time after a
confirmation. A full page offers **Load More**; a short page ends the list.

The server menu also opens **Audit Log…**, which pages `GET /guilds/{guild}/audit-logs`
100 entries at a time with the last entry ID as the cursor. Each row shows the action
name, the actor, the target and the reason, with the timestamp derived from the entry
snowflake. Unknown action numbers fall back to `Action N`. The per-field change diff and
the raw options were not projected in this batch; the audit log diff section below adds
them.

Offline tests cover the AppModel calls and the fixture service counters. Live
permission behavior and visuals remain unverified.

### Audit log filters (2026-11-18)

`guild_audit_log` takes an `AuditLogFilter` instead of a bare `before` cursor:

```rust
pub struct AuditLogFilter {
    pub user_id: Option<u64>,
    pub action_type: Option<u16>,
    pub before: Option<u64>,
    pub after: Option<u64>,
}
pub const MAX_AUDIT_ACTION_TYPE: u16 = 1000;
```

An absent field is left out of the query rather than sent empty, and the parameters are
appended in the order `user_id`, `action_type`, `before`, `after`. `before` and `after` may
both be set, which asks for the entries between the two ids. Validation runs before the
transport: a zero `user_id`, `before` or `after` is `Error::InvalidId`, and an
`action_type` outside `1..=MAX_AUDIT_ACTION_TYPE` is `Error::InvalidLimit`. The bound only
rejects a value no action can carry, so a new action type needs no code change.

`pc-ffi` mirrors it as `AuditLogFilterView`, and the app's `AuditLogFilter` carries
`userID`, `actionType`, `before` and `after` with `isEmpty` and `paging(before:)`, which
keeps the actor and action while moving the cursor. The viewer gained a filter row above
the list: an actor menu built from the users the log reported, an action menu built from
the action types the viewer can name, and a **Clear Filters** button that appears only
while something is filtered. Both filters are server-side, so changing one reloads the
first page rather than narrowing what is already on screen. The mock honours the actor and
action filters before cutting the page and applies `after` as a lower bound on the entry
id. The filter row has not been checked visually.

## Voice moderation, mute windows and the unread divider (2026-11-17)

`pc-http::set_member_voice_state` sends `PATCH /guilds/{guild}/members/{user}` with
`mute` and/or `deaf` and rejects a call where both are `None` as
`Error::InvalidChannelSettings`, so an empty PATCH never reaches the server.
`pc-ffi` exposes `set_member_voice_state(guild, user, mute, deaf)` returning the
projected `MemberView`. The member context menu gained a **Voice** submenu with
**Server Mute**, **Server Deafen**, **Remove Server Mute** and **Remove Server
Deafen**; the two applies ask for a native confirmation and the whole submenu is
disabled for the current user. `AppModel.setMemberVoiceState` refreshes the directory
after the call and the row's inline notice names which state changed. `MemberView` and
the app's `Member` now carry the server mute and deafen flags, so the menu shows the
current state; see the voice participants section below.

`update_channel_notifications` now also takes `mute_config` (a `ChannelMuteConfig`
record with `selected_time_window` and an ISO 8601 `end_time`), `suppress_everyone`
and `suppress_roles`. An empty or control-character `end_time` is rejected locally,
and `None` clears the window while keeping the override. The account projection
parses all three back into `ChannelNotificationSettingsView`.

`ChannelNotificationsView` offers the mute durations Discord offers — 15 minutes,
1 hour, 8 hours, 24 hours and until the user turns it back on — plus a reset that
drops the channel override. A chosen duration sends its seconds with an `end_time`
of now plus the window; the indefinite option sends a window of 0 with no end time.
The core cannot send an explicit null `mute_config`, so the reset unmutes the channel
and clears the window instead. The sheet shows the current window and its end time,
and adds `@everyone` and role-mention suppression toggles that stay disabled while
the channel is not muted. The view's state lives in an `@Observable
ChannelNotificationsModel` that owns loading, saving, the error and the retry counter,
so the durations are testable without the view. `ChannelMuteWindowTests` covers the
mock round-trip, the malformed end time and the seconds each duration sends; the
layout has not been checked visually.

`MessageListPlan.unreadDividerIndex(items:lastRead:hasUnread:)` returns the row index
of the first message newer than the channel's last-read message, and `nil` when the
channel is read, the marker is unknown, or the marker is outside the loaded window.
`AppModel.lastReadID(for:)` returns the acknowledged marker for a known channel and
`nil` otherwise, and `ChatView` passes it with the channel's unread flag; before this
the inputs were never supplied, so the divider could not appear in the running app.
`readStates` is not observed, so the accessor is read during a render that
`applyReadStates()` already triggers through the channel arrays.
`MessageListView` draws the divider inside that row rather than as a row of its own,
so row identity, cached heights and the scroll anchor are untouched; `HeightKey`
gained a `divider` flag so only the rows that gained or lost the divider are
remeasured. `UnreadDividerTests` covers the placement, the day-boundary case and the
`nil` cases. The divider has not been checked visually.

## Guild roles and emoji (2026-11-17)

`pc-http` adds `create_guild_role`, `modify_guild_role`, `delete_guild_role` and
`modify_guild_role_positions` over `POST /guilds/{id}/roles`,
`PATCH`/`DELETE /guilds/{id}/roles/{role}` and `PATCH /guilds/{id}/roles`. A role name
is capped at 100 characters with no control characters, a colour at `0xFF_FFFF`, a
modify call with no fields is rejected as `Error::InvalidChannelSettings` and an empty
position list as `Error::InvalidRolePositions`. `pc-ffi` exposes the four methods plus
`GuildRoleView { id, name, color, hoist, position, permissions, mentionable, managed }`
and `GuildRolePosition { id, position }`.

`create_guild_emoji`, `modify_guild_emoji` and `delete_guild_emoji` cover
`POST /guilds/{id}/emojis` and `PATCH`/`DELETE /guilds/{id}/emojis/{emoji}`. An emoji
name is 2–32 ASCII alphanumerics or underscores, `image` is a non-empty base64 data
URI, a role allow-list rejects a zero ID and a modify call with no fields is
`Error::InvalidChannelSettings`. They return the existing `GuildEmojiView`.
`DiscordClientService` gained the matching mutations with throwing defaults, and the server
menu opens **Emoji…**: a sheet that lists the guild's emoji, uploads PNG, JPEG or GIF up to
256 KB as a base64 data URI, renames one and deletes one behind a confirmation. The upload
checks the extension and size before reading, so a rejected file never reaches the service.
The sheet calls `model.service` directly rather than caching through `AppModel`, and keeps
its own error state. It has not been checked visually.

The server menu opens **Roles…**, a sheet listing roles highest position first with
`@everyone` pinned last. It creates a role from a name, renames inline, recolours from
a fixed nine-entry palette (default clears the colour to 0), toggles hoist and
mentionable, deletes behind a confirmation and moves a role one step up or down by
swapping positions with its neighbour. Managed roles are read-only, and `@everyone` keeps
its name, position and existence but can be recoloured.
`Role` gained `isMentionable` and `isManaged`, and `CoreDiscordClient` maps
`GuildRoleView` with colour 0 becoming `nil`. In the real client the list comes from the
READY projection, which carries hoist, mentionable and managed, so the badges and the
managed read-only state are visible from the first load. `RoleManagementTests` covers the
mock round-trip; the sheet has not been checked visually.

## Voice participants, member roles and stickers (2026-11-17)

`pc-account` gained a `VoiceState` record and a `voice_states` map keyed by user id, because
a user occupies at most one voice channel. READY nests the states under their guild and
`VOICE_STATE_UPDATE` carries them at the top level; both feed the same merge, which fills only
the fields the payload supplies. A payload with a null `channel_id` removes the entry instead
of keeping a half-empty record, and a malformed payload is ignored. `pc-ffi` exposes
`VoiceStateView { user_id, channel_id, guild_id, session_id, mute, deaf, self_mute, self_deaf,
suppress }` and `voice_states(guild, channel)`, which returns one channel's participants
ordered by user id and filtered to the requested guild. `MemberView` gained `mute` and `deaf`,
`None` when the member payload omits them.

`DiscordClientService` gained `VoiceParticipant` and `voiceParticipants(guild:channel:)`;
`CoreDiscordClient` maps the FFI record with an unreported flag reading as `false`, and
`MockDiscordClient` seeds the first voice channel of every guild with two participants plus
join/leave helpers for tests. `VoiceController` keeps a `participants` list refreshed on join,
on leave and on demand, fenced by call ticket and channel; a failed refresh keeps the previous
list and does not set a connection error. `VoiceConnectionPanel` renders one row per
participant with icons for server mute, server deafen, self mute, self deafen and suppression,
and says "No one else is here" when the list is empty.

The member context menu gained a **Roles** submenu listing the assignable roles as toggles,
with a checkmark on the roles the member already holds. `AppModel.assignableRoles(guild:)`
excludes `@everyone` and managed roles, and `AppModel.setMemberRoles` sends the member's whole
role set because the service replaces it rather than patching one entry. The submenu is
disabled for the current user, and the row's inline notice names the role that was added or
removed.

`pc-http` adds `create_guild_sticker`, `modify_guild_sticker` and `delete_guild_sticker` over
`POST /guilds/{id}/stickers` and `PATCH`/`DELETE /guilds/{id}/stickers/{sticker}`. A sticker
name is 2–30 characters, a description at most 100, tags one emoji or one `:shortcode:` of at
most 32 characters, `image` a non-empty base64 data URI, and a modify call with no fields is
`Error::InvalidChannelSettings`. `pc-ffi` exposes the three methods returning the existing
`StickerView`. The server menu opens **Stickers…**, a sheet that lists the guild's stickers,
uploads PNG, APNG or GIF up to 512 KB as a base64 data URI, edits name, description and tags
inline and deletes behind a confirmation. The file is type- and size-checked before it is read,
so a rejected file never reaches the service.

Server mute and deafen are now visible: `Member` carries `isServerMuted` and
`isServerDeafened`, the member row shows an icon for each, and the **Voice** submenu disables
the action that is already applied. A deaf-only call no longer clears an existing mute in the
mock, matching the core, which sends only the supplied flags.

Offline tests cover the projection, the participant refresh, the role toggle and the sticker
round-trip. Nothing here was verified against a live account, and screen capture is blocked in
this environment, so no UI change was checked visually.

## Account settings, audio devices and message markdown (2026-11-17)

### Profile and account preferences

`pc-http::modify_current_user` sends `PATCH /users/@me` with only the supplied fields:
`username`, `global_name`, `avatar` as a base64 data URI, or an explicit `null` avatar when
`clear_avatar` is set. A username is 2–32 characters of `a-z`, digits, `.` and `_`; a display
name is 1–32 printable characters; an avatar must be a `data:image/…;base64,` URI. Supplying
both an avatar and `clear_avatar` is `Error::InvalidImage`, and a call with no fields is
`Error::InvalidProfile`. The call returns the updated user.

`pc-http::modify_user_settings` takes a `UserSettingsPatch` and sends
`PATCH /users/@me/settings` with only the supplied keys: `status` (`online`, `idle`, `dnd` or
`invisible`), `custom_status` (`text` and `emoji_name`, or an explicit `null` to clear),
`theme` (`dark` or `light`), `locale` (up to 35 alphanumerics, `-` and `_`),
`message_display_compact`, `inline_attachment_media`, `render_embeds`, `gif_auto_play` and
`animate_emoji`. A custom status is at most 128 characters and may contain `\n` but no other
control character; an emoji name is at most 64 characters; clearing and setting a custom status
in one call is rejected; an empty patch is `Error::InvalidProfile`. The body is built once and
reused, so the caller folds exactly what it sent.

`pc-ffi` exposes both as `modify_current_user(username, global_name, avatar, clear_avatar)`,
returning the projected `AccountUser`, and `modify_user_settings(patch)`, returning nothing.
Each applies the result to the account projection (`USER_UPDATE` and `USER_SETTINGS_UPDATE`
respectively) and pushes `Change::AccountInvalidated`; a projection miss does not fail the
write.

`pc-account` folds `USER_SETTINGS_UPDATE` with one rule set: an absent key leaves the stored
value, `custom_status: null` clears the custom status, and a value that is not an object is
ignored rather than treated as a clear. The custom status is stored as a kind-4 activity with
the text in `state` and the emoji name in `name`, a field kind 4 never uses otherwise.
`UserSettings` models `theme`, `locale`, `message_display_compact`, `inline_attachment_media`,
`render_embeds`, `gif_auto_play` and `animate_emoji`, each `None` until the gateway reports it;
a key the projection does not model is ignored.

### My Account pane

Settings → **My Account** edits the signed-in account. **Change Avatar…** opens a file importer
limited to PNG, JPEG and GIF; `AvatarUpload.dataURI` checks the type and the 8 MB cap before
reading, so an oversized file is never loaded, and sends the bytes as a base64 data URI.
**Remove Avatar** is disabled when the projected user has no avatar URL. The username and
display-name fields validate locally through `AccountProfileValidation` — username 2–32 of
`a-z`, `0-9`, dot and underscore, display name 1–32 — and **Save** stays disabled while a field
is invalid or unchanged. The status picker covers the four presence states, the custom-status
text is capped at 128 characters, and **Save Status** and **Clear Custom Status** send the
settings patch. Failures land in `AppModel.accountSettingsError` and render as a caption line.

`AppModel.updateProfile` replaces `currentUser` with the returned projection;
`AppModel.updateAccountSettings` re-reads `currentUser()` after the write so the cached user
carries the new status. The custom-status text is prefilled from the first projected activity
string and the emoji field starts empty, because `AccountUser` carries activity display strings
only, so saving a status after loading sends the text without the emoji.

### Account preference controls (2026-11-18)

`pc_account::UserSettings` holds `theme`, `locale`, `message_display_compact`,
`inline_attachment_media`, `render_embeds`, `gif_auto_play` and `animate_emoji`, each `None`
until the gateway reports it. `pc-ffi` projects it as `UserSettingsView` on
`AccountProjection.settings`, and `CoreDiscordClient.userSettings` maps it into the app's
`UserSettings` without inventing a default for a preference the core has not reported.

`AppModel.userSettings` exposes the projection, and `AppModel.setUserSettings` writes through
`modify_user_settings` and then re-reads the projection, merging the patch locally only when
the read returns nothing, so a failed projection read does not discard the write.

The **Preferences** section of Settings → **My Account** has a theme picker (dark or light), a
locale field, and toggles for compact messages, inline attachment media, embeds, GIF autoplay
and animated emoji, with **Save Preferences** sending the patch. The controls are seeded once
from the projection, so a later projection refresh cannot overwrite an edit in progress.
`AccountPreferencesTests` covers the projection mapping, the seeding and the write; the pane has
not been checked visually, and nothing here was verified against a live account.

### Voice & Video pane

Settings → **Voice & Video** selects the input and output endpoint by CoreAudio device UID,
sets input and output volume, picks the input mode (voice activity or push to talk) and edits
the push-to-talk key name, which stays disabled unless the mode is push to talk.
`VoiceDeviceSettings` is persisted in `UserDefaults` under
`PaneCord.voiceDevices` with tolerant decoding: unknown values and out-of-range levels fall
back to defaults, and a blank push-to-talk key becomes `Control`. Devices are enumerated
through the CoreAudio HAL behind `VoiceDeviceListing`, so output devices are listed too; blank
and duplicate UIDs are dropped, a blank name falls back to the UID, and each list is sorted by
localized name. `System Default` is the nil selection. The pane says so when the HAL reports no
devices, and when a saved UID is missing it says the system default is used until the device
returns.

Saving posts `.voiceDeviceSettingsChanged`. `VoiceController` observes it and re-applies the
selection to the running engine, and `VoiceAudioEngine.start()` applies the saved settings
before starting. `VoiceAudioEngine.apply` sets `kAudioOutputUnitProperty_CurrentDevice` on the
input and output audio units, sets `inputNode.volume` and `mainMixerNode.outputVolume`, and
returns a message on failure while keeping the previous device; that message reaches the
existing voice error path. Push-to-talk is enforced; see
[push-to-talk and device recovery](#push-to-talk-and-device-recovery-2026-11-18).

### Push-to-talk and device recovery (2026-11-18)

`PushToTalkGate { mode, held }` decides whether a captured buffer is forwarded: voice activity
always forwards, push to talk forwards only while the key is held, and `PushToTalkGate.closed`
drops capture regardless of mode so a held key cannot leak into the next call.
`VoiceAudioEngine` stores the gate in an atomic flag the capture tap reads without locking or
allocating, and `start()` resets it.

`PushToTalkKeyMonitor` maps the stored name to a modifier (`Control`, `Option`, `Command`,
`Shift`) or a single character, installs a global and a local `NSEvent` monitor for the
matching event mask and reports the held state through a callback. An unrecognised name keeps
the gate closed and returns a note; a missing global monitor returns a note that the key only
responds while PaneCord is in front, because global events need accessibility trust.

`VoiceController` applies the saved mode on start and on `.voiceDeviceSettingsChanged`: leaving
push to talk stops the monitors and opens the gate for voice activity, and entering it starts
the monitors for the configured key. A level change alone leaves the monitors in place, and
`stop()` closes the gate and stops the monitors.

A device that disappears falls back to the system default through `VoiceAudioEngine.apply`,
which keeps the previous device and returns a message on failure, and a hot-plug observer
re-applies the saved selection mid-call. `PushToTalkTests` and `VoiceControllerTests` cover the
gate, the key mapping and the controller transitions; the key, the accessibility prompt and
real device removal were not exercised, and nothing here was verified against a live account.

### Pin and unpin

`pc-ffi` adds `pin_message(channel, message)` and `unpin_message(channel, message)` next to
`channel_pins`. Both reject a zero channel or message ID with `CoreError::InvalidState` before
touching the transport and then delegate to the existing `set_message_pin` write path, which
sends `PUT`/`DELETE /channels/{id}/pins/{message}` with no body. The Swift client still calls
`set_message_pin(channel:message:pinned:)`, so the wrappers are an FFI convenience rather than a
new UI path; the message menu's Pin/Unpin action and the authoritative re-read of the pin list
are unchanged.

### Inline code and backslash escapes

`MessageContentRenderer` resolves inline code spans and backslash escapes before the Foundation
markdown parse, so neither reaches the parser. A run of n backticks opens a span closed by the
next run of exactly n backticks; the content becomes a literal substitution carrying `.code`,
so it renders monospaced, scales with the surrounding heading, quote or embed size, and no
emphasis, link, mention or emoji rule fires inside it. A single leading and trailing space is
trimmed when the content is not all whitespace. An unclosed span stays literal, backticks
included.

A backslash before ASCII punctuation renders that character literally and drops the backslash.
The escaped character is substituted in place, so it keeps the emphasis around it. The
escapable set is ASCII punctuation spelled out as ranges, matching `pc-markdown`'s
`is_ascii_punctuation`; a backslash before anything else keeps both characters. Neither rule
fires inside a code span or a fenced block, because fenced blocks are split out before inline
parsing and a code span consumes its content wholesale.

`InlineCodeAndEscapeTests` covers the span lengths, the unclosed case, the escape set and the
suppression inside code. The rendering has not been checked visually, and nothing in this
section was verified against a live account.

## AutoModeration rules (2026-11-18)

`pc-model` carries `AutoModRule` with `AutoModTriggerMetadata` and a list of
`AutoModAction`, and `pc-http` adds three calls over
`/guilds/{guild}/auto-moderation/rules`:

| Action | Route | Validation |
|---|---|---|
| List rules | `GET /guilds/{guild}/auto-moderation/rules` | non-zero guild |
| Create | `POST /guilds/{guild}/auto-moderation/rules` | non-zero ids, name, event and trigger types, trigger metadata lengths, timeout range, at least one action |
| Enable/disable and rename | `PATCH /guilds/{guild}/auto-moderation/rules/{rule}` | non-zero guild and rule, name 1–100 control-free characters, at least one field |
| Delete | `DELETE /guilds/{guild}/auto-moderation/rules/{rule}` | non-zero guild and rule |

The modify body carries only the supplied `enabled` and `name`, and a call with neither is
`Error::InvalidChannelSettings` before the request.

`create_automod_rule` takes the guild, name, `event_type`, `trigger_type`, the keyword
filter, regex patterns, presets, allow list, mention limit, the block/alert/timeout flags
with their channel and duration, the exempt role and channel lists and `enabled`. The guild,
the alert channel and every exempt id must be non-zero; the name uses the shared rule;
`event_type` must be 1..=2 and `trigger_type` 1..=6; a keyword rule needs at least one
keyword or regex pattern and a mention-spam rule a mention limit of 1..=100; a keyword is at
most 60 characters, a regex pattern 260 and an allow-list entry 60; a timeout must be
60–2 419 200 seconds; and a call with no block, alert and timeout is
`Error::InvalidChannelSettings`. Trigger-metadata keys are inserted only when supplied, so
an empty list is omitted rather than sent as `[]`, and the actions array is assembled from
the three flags in block, alert, timeout order.

`pc-ffi` exposes `automod_rules`, `create_automod_rule`, `modify_automod_rule` and
`delete_automod_rule` returning `AutoModRuleView` with the nested trigger, action and
action-metadata records. `DiscordClientService` gained the list, create, modify and delete
methods with throwing defaults, and `CoreDiscordClient` maps the record into the app's
`AutoModRule`, which keeps the event and trigger kinds as enums with an `unknown` case so an
unrecognised rule still lists, and builds a summary line from the keyword count, the mention
limit, the action titles and the exemption counts.

The server menu opens **AutoMod…**, a sheet with one row per rule: the trigger badge, the
summary line, an enable toggle, and a menu with **Rename…** and **Delete** behind a
confirmation. `AppModel` caches the rules per guild in `autoModRulesByGuild`, resolves the
owning guild from the rule id, folds each confirmed response back into the cache and surfaces
failures through `autoModError`, which the next success clears.

**New Rule…** opens `AutoModRuleForm`, which builds an `AutoModRuleDraft` and calls
`createAutoModRule`. The form has a rule-name field, a segmented event picker (message sent or
member updated), a trigger menu over the five kinds Discord defines (keyword, spam, keyword
preset, mention spam, member profile), and the fields the chosen trigger reads: keyword and
regex token lists for a keyword rule, the three preset checkboxes for a keyword-preset rule,
and a mention-limit stepper bounded to 1–100 for a mention-spam rule. The action section has a
block-the-message checkbox, a send-an-alert checkbox that reveals a text-channel picker, and a
time-the-member-out checkbox that reveals a minute stepper bounded to 1–40 320; exempt roles
and exempt channels are picked from the guild's roles and text channels, and an enabled
checkbox sits last.

`AutoModRuleDraft.validationFailure` mirrors the core's limits in the same order — a non-empty
name of at most 100 characters, a valid event and trigger, at least one keyword or pattern for
a keyword rule, at least one preset for a preset rule, the 60-character keyword and allow-list
caps, the 260-character pattern cap, a mention limit of 1–100 for a mention-spam rule, at least
one action, and a timeout of 60–2 419 200 seconds — so **Create** stays disabled and an invalid
draft never reaches the service. A successful create dismisses the form; a failure leaves it
open with `autoModError` under the fields. `AutoModerationTests` covers the mock round-trip,
the cache, the error path and the summary, and `AutoModCreationTests` the draft limits, the
create round-trip and the form; the sheet has not been checked visually,
and nothing here was verified against a live account.

## Guild scheduled events (2026-11-18)

`pc-model` carries `ScheduledEvent` and `ScheduledEventMetadata`, and `pc-http` adds five
calls over `/guilds/{guild}/scheduled-events`:

| Action | Route | Validation |
|---|---|---|
| List events | `GET /guilds/{guild}/scheduled-events` | non-zero guild |
| Create | `POST /guilds/{guild}/scheduled-events` | name, description, entity type, start/end time, channel/location rules |
| Modify | `PATCH /guilds/{guild}/scheduled-events/{event}` | non-zero ids, supplied fields only, at least one field |
| Delete | `DELETE /guilds/{guild}/scheduled-events/{event}` | non-zero guild and event |
| Interested users | `GET /guilds/{guild}/scheduled-events/{event}/users?limit=100&with_member=false` | non-zero guild and event |

Validation runs before the transport. A zero guild, event or channel id is
`Error::InvalidId`. The name uses the shared 1–100 character control-free rule. A
description is at most 1 000 characters and may contain `\n` but no other control
character. `entity_type` must be 1..=3 and `status` 1..=4. The start time must have the
`YYYY-MM-DDTHH:MM:SS` shape with an optional fractional part and an optional `Z` or
`±HH:MM` offset; only the shape is checked, because Discord owns the calendar. An end time
earlier than the start is rejected. A stage or voice event requires a channel, and an
external event forbids one and requires a non-empty location. A modify call with no fields
is `Error::InvalidChannelSettings`. Creation always sends `privacy_level: 2`.

`pc-ffi` exposes all five calls, with the four event calls returning `ScheduledEventView`
and the interested-users call returning `AccountUser` records. `DiscordClientService` gained
the five methods with throwing defaults, and `AppModel` caches the events per guild in
`scheduledEventsByGuild`, resolves the owning guild from the event id, folds each confirmed
response back into the cache and surfaces failures through `scheduledEventError`.

The server menu opens **Events…**: a sheet with one row per event showing its status, start
time, place and interested count, a **New Event** button and an inline editor for the name,
description, start, optional end, entity type, channel or location. A delete asks for a
confirmation first. The sheet has not been checked visually, and nothing here was verified
against a live account.

### Cover image (2026-11-18)

`create_guild_scheduled_event` gained `image: Option<String>` and
`modify_guild_scheduled_event` gained `image: Option<String>` plus `clear_image: bool`. The
value is a base64 data URI, checked with the same `validate_avatar_data` rule the avatar
routes use, so a plain URL is `Error::InvalidImage` before the transport is touched. On a
modify, `clear_image` writes `"image": null` and asking for both at once is
`Error::InvalidImage` rather than a silent precedence.

`ScheduledEventView` already carried `image`; the app's `ScheduledEvent` now keeps it as
`imageHash` and gained `guildID`, because the CDN path is
`guild-events/{event}/{hash}.png?size=1024` and the event id alone is not enough. `imageURL`
is nil when either half is missing or the hash is empty. `ScheduledEventDraft` carries
`image` and `clearImage` with a `validationFailure` that rejects both at once and rejects a
value that is not a `data:image/...;base64,` URI, and `isEmpty` counts either field so a
cover-only edit is not dropped as a no-op.

The editor shows a 44×28 thumbnail of the current cover with **Choose…** and **Remove**
buttons. Choosing opens an `NSOpenPanel` limited to PNG and JPEG with a 10 MB ceiling, reads
the file and builds the data URI; the failure text appears above the save row. The picker
and the thumbnail have not been checked visually.

## Pin and unpin from the UI (2026-11-18)

`AppModel` keeps `pinnedMessageIDs` as a per-channel set and `pinError` as the last
failure, cleared by the next success. `refreshPins(channel:)` re-reads `channel_pins`,
records the ids and applies them to the timeline. `setPinned(_:pinned:)` writes through
`set_message_pin` and then either re-reads the authoritative list when the channel already
had a cache entry or folds the confirmed id into the cache and the timeline when it did
not.

The message context menu offers **Pin Message** or **Unpin Message** from `message.pinned`,
gated on `canPin`, which `ChatView` binds to `AppModel.canModerateMessages(in:)` — the same
`MANAGE_MESSAGES` check that guards deleting another member's message. The pinned-messages
sheet unpins a row in place: it marks the row busy, calls `setPinned(_:pinned: false)` and
removes the row only once the service confirms, showing `pinError` in the sheet otherwise.
`MockDiscordClient` layers a per-channel pinned-id set over the seeded history and rejects
unknown or zero ids. `PinActionsTests` covers the mock round-trip, the cache, the error
path and the protocol default; the menu and sheet have not been checked visually.

## Audit log change diffs (2026-11-18)

`pc_http::AuditLogEntry` now keeps the `changes` array and the `options` object that the
wire payload carries. `AuditLogChange { key, old_value, new_value }` keeps both sides
optional, because a create has no old value and a delete no new value. A custom
deserialiser drops a change entry that carries no `key`, so one malformed element cannot
fail the whole page.

`pc-ffi` projects them into `AuditLogChangeView { key, old_value, new_value }` and a text
`options` field. One helper renders every JSON value: a string loses its quotes, a number
or boolean keeps its literal form, an array or object keeps its compact JSON, and `null`
becomes `None`.

`AuditLogView` draws each change under its entry as `label: old → new`, with the old value
struck through in red and the new value in green; a missing side renders as an em dash.
Well-known keys get a readable label (`name`, `color`, `permissions`, `hoist`,
`mentionable`, `topic`, `nsfw`, `bitrate`, `user_limit`, `slowmode_seconds`, `$add`,
`$remove`) and anything else keeps the raw key. The options object renders as a single
truncated caption line under the diff.

`MockDiscordClient` seeds a colour change, a channel rename, a role add, a role remove and
a bulk delete that carries options, so the viewer has a created, a removed and a two-sided
change to render. `AuditLogDiffTests` covers the seeds, the core projection of both sides
and of options, the entry without changes, the label table and the raw-key fallback. The
viewer has not been checked visually, and nothing here was verified against a live account.

## Guild welcome screen (2026-11-18)

`pc_model::WelcomeScreen` carries an optional guild id, an optional description and a list
of `WelcomeChannel { channel_id, description, emoji_id, emoji_name }`. `pc-http` adds two
calls over `/guilds/{guild}/welcome-screen`:

| Action | Route | Validation |
|---|---|---|
| Read | `GET /guilds/{guild}/welcome-screen` | non-zero guild |
| Replace | `PATCH /guilds/{guild}/welcome-screen` | non-zero guild, description ≤ 140 characters, ≤ 5 channels, each channel id non-zero, each channel description ≤ 42 characters, no duplicate channel |

The description may contain `\n` but no other control character; a channel description
allows no control character at all. The body carries only the supplied description, the
channel list and `enabled`, so an empty description with no channels disables the screen.
A guild without a screen returns an empty one rather than an error.

`pc-ffi` exposes `guild_welcome_screen(guild)` and
`modify_guild_welcome_screen(guild, description, channels, enabled)` returning
`WelcomeScreenView { guild_id, description, welcome_channels }` with
`WelcomeChannelView { channel_id, description, emoji_id, emoji_name }`.

`DiscordClientService` gained `welcomeScreen(guild:)` and
`modifyWelcomeScreen(guild:description:channels:enabled:)` with throwing defaults, and
`CoreDiscordClient` maps the record into the app's `WelcomeScreen`, which projects an
unattributed screen onto guild zero instead of failing the read. The app's `WelcomeScreen`
carries the limits as `WelcomeScreen.Limits` and a `validationFailure` that mirrors the
core's checks in the same order — the 140-character description, the five-channel limit,
then each channel's id, its 42-character description and uniqueness — so the sheet and
`AppModel` both refuse a screen the core would reject and an invalid update never reaches
the network.

The server menu opens **Welcome Screen…**, a sheet with a welcome-message field, up to five
channel rows (a channel picker, a description field and an emoji name), an enable toggle
and a character counter per field. `AppModel` caches the screen per guild in
`welcomeScreensByGuild` and surfaces failures through `welcomeScreenError`, which the next
success clears. The core reports no `enabled` flag, so `WelcomeScreen.isEnabled` is derived
from the content: a screen disabled while keeping its description reads back as enabled.
`MockDiscordClient` seeds a screen for the first guild only and layers a save over it,
storing a disabled screen empty so a read reflects the toggle. `WelcomeScreenTests` covers
the seeds, the round-trip, the limits, the duplicate rejection, the derived enable flag and
the error path; the sheet has not been checked visually.

## Stage instances (2026-11-18)

`pc_model::StageInstance` carries the id, optional guild and channel ids, the topic,
`privacy_level` (1 live, 2 scheduled to end), `discoverable_disabled` and an optional
`guild_scheduled_event_id`. `pc-http` adds four calls:

| Action | Route | Validation |
|---|---|---|
| Read | `GET /stage-instances/{channel}` | non-zero channel |
| Create | `POST /stage-instances` | non-zero channel, topic 1–120 control-free characters, privacy level 1 or 2 |
| Modify | `PATCH /stage-instances/{channel}` | non-zero channel, supplied fields only, at least one field |
| Delete | `DELETE /stage-instances/{channel}` | non-zero channel |

A 404 on the read maps to `Ok(None)`: a stage channel without a live instance is the normal
case, not an error. A topic is single-line, and a privacy level outside 1..=2 is
`Error::InvalidChannelSettings` before the request.

`pc-ffi` exposes `stage_instance(channel)` returning `Option<StageInstanceView>`,
`create_stage_instance(channel, topic, privacy_level, send_start_notification)`,
`modify_stage_instance(channel, topic, privacy_level)` and `delete_stage_instance(channel)`.

`DiscordClientService` gained `stageInstance(channel:)`, `startStage`, `modifyStage` and
`endStage` with throwing defaults, and `AppModel` caches the live instance per channel in
`stageInstances`, refuses a topic the core would reject before the network and surfaces
failures through `stageError`. `StagePanel` sits above the chat whenever the selected channel
is a stage channel: it shows the live topic and a privacy badge with **Edit Topic** and
**End Stage** behind a confirmation, or a start form with a topic field and character
counter, a privacy picker and a notify toggle. There is no separate stage audio pipeline:
stage audio uses the existing voice path, and `join_voice` accepts a channel of kind 2
(guild voice) or kind 13 (stage), so the panel's **Join Stage** opens the same call a voice
channel does. Offline tests cover the wire contract, the 404 mapping, the create and modify
bodies, the delete route, the validation and the accepted channel kinds; the panel has not
been checked visually, and nothing was verified against a live account.

## Browsable unicode emoji picker (2026-11-18)

`UnicodeEmoji` gained a browsable catalogue next to the shortcode table. `Category` has
eight cases — smileys and people, animals and nature, food and drink, activities, travel and
places, objects, symbols, flags — each with a title and an SF Symbol for the strip.
`Entry { character, name, keywords }` is one cell; every character is a single grapheme
cluster, so a cell draws one glyph and an insertion adds one character to the draft.
`catalogue` is the ordered list of `Section { category, entries }`, `entries(in:)` returns
one category and `search(_:)` filters the whole catalogue by shortcode substring or keyword
substring, case-insensitively, returning everything for an empty query.

`EmojiPickerView` gained a `Scope` of either the guild's custom emoji or one unicode
category, a horizontal category strip above the grid and one search field. The guild's
custom emoji are the leading category, and a search spans both them and the unicode
catalogue; a category button clears the query. Selecting a unicode emoji calls
`onUnicodeEmoji`, which `ChatView` routes through `ComposerInput.insert`, so the character
lands at the caret exactly like a custom emoji token and the message needs no client-side
rendering. The catalogue is curated rather than Discord's full set, and an unknown name
still produces no suggestion instead of a wrong glyph. `UnicodeEmojiCatalogueTests` covers
the absence of duplicate characters and shortcodes, the keyword and grapheme invariants,
the category grouping and the prefix, substring, keyword and case-insensitive searches; the
picker has not been checked visually.

## Soundboard (2026-11-18)

`pc_model::SoundboardSound` carries the id, an optional guild id, the name, an optional
`volume`, optional `emoji_id` and `emoji_name`, `available` and an optional `user_id`.
`pc-http` adds six calls:

| Action | Route | Validation |
|---|---|---|
| Default sounds | `GET /soundboard-default-sounds` | none |
| Guild sounds | `GET /guilds/{guild}/soundboard-sounds` | non-zero guild |
| Create | `POST /guilds/{guild}/soundboard-sounds` | non-zero guild, name 1–32 control-free characters, `data:audio/…;base64,` payload, volume 0.0–1.0, emoji name ≤ 64 characters |
| Modify | `PATCH /guilds/{guild}/soundboard-sounds/{sound}` | non-zero ids, supplied fields only, at least one field |
| Delete | `DELETE /guilds/{guild}/soundboard-sounds/{sound}` | non-zero guild and sound |
| Play | `POST /channels/{channel}/send-soundboard-sound` with `sound_id` | non-zero channel and sound |

An audio payload gets its own `Error::InvalidAudio` variant rather than reusing
`InvalidImage`: the value must start with `data:audio/`, carry a non-empty subtype and
contain `;base64,`. A volume outside 0.0..=1.0 is `Error::InvalidChannelSettings`, and a
modify call with no fields is the same error, both before the request.

`pc-ffi` exposes all six as `default_soundboard_sounds`, `guild_soundboard_sounds`,
`create_guild_soundboard_sound`, `modify_guild_soundboard_sound`,
`delete_guild_soundboard_sound` and `send_soundboard_sound`, returning
`SoundboardSoundView { id, guild_id, name, volume, emoji_id, emoji_name, available, user_id }`.
The view drops the `Eq` derive the other view records carry because `volume` is an `f64`,
matching `AttachmentView`.

`DiscordClientService` gained the six methods with throwing defaults, and
`CoreDiscordClient` maps the record into the app's `SoundboardSound`, which treats a missing
guild id as one of Discord's defaults and a missing volume as full volume.
`MockDiscordClient` seeds deterministic default and guild sounds, marks the third guild sound
unavailable, layers create/modify/delete over the seeded world and records the last accepted
play, rejecting an unavailable sound the way the core would.

`SoundboardPicker` sits in the connected-voice panel and draws the default sounds followed by
the guild's own as a grid; an unavailable sound stays visible, disabled and dimmed, and a play
failure appears inline from `soundboardError`. The server menu opens **Soundboard…**, a sheet
that lists only the guild's sounds with their volume and emoji, edits name, volume and emoji
inline, deletes behind a confirmation and uploads a file. `SoundboardUpload` accepts MP3 and
OGG up to 512 KB, checks the extension and size before reading, and builds the
`data:audio/mpeg;base64,` or `data:audio/ogg;base64,` URI. `AppModel` caches the defaults and
each guild's sounds in `defaultSoundboardSounds` and `soundboardSoundsByGuild`, folds create,
modify and delete into that cache and surfaces failures through `soundboardError`, which the
next success clears. The app's name validation requires 2–32 characters, so it is stricter
than the core's non-empty 32-character cap. Playing a sound is the send request only; the app
does not play it locally. `SoundboardTests` covers the seeds, the round-trip, the last play,
the unavailable and unknown rejections, the file checks, the cache, the error path and the
core projection; the grid and the sheet have not been checked visually, and nothing here was
verified against a live account.

## Application commands (2026-11-18)

`pc_model::ApplicationCommand` carries the id, optional application and guild ids, name,
description, `kind` (1 chat input, 2 user context, 3 message context) mapped to the wire field
`type`, a list of `CommandOption`, `integration_types` and `contexts`. `CommandOption` carries
name, description, `kind` (3 string through 11 attachment), `required`, nested options and
`CommandChoice { name, value }`. Every optional or collection field defaults, so a minimal
payload parses.

`pc-http` adds three calls:

| Action | Route | Validation |
|---|---|---|
| Global commands | `GET /applications/{application}/commands` | non-zero application |
| Guild commands | `GET /applications/{application}/guilds/{guild}/commands` | non-zero application and guild |
| Invoke | `POST /interactions` | non-zero application, channel and command, non-zero guild when supplied, options must be an array |

The invocation body is a type-2 interaction: `application_id`, `channel_id`, `guild_id` only
when a guild is supplied, and `data` with the command id, `type: 1` and the options array. A
zero id is `Error::InvalidId` and a non-array options value is
`Error::InvalidChannelSettings`, both before the transport. The call returns the raw response
body, which the caller would render or ignore depending on the response type.

`pc-ffi` exposes `global_application_commands`, `guild_application_commands` and
`invoke_application_command`, projecting `ApplicationCommandView`, `CommandOptionView` and
`CommandChoiceView`; a choice value is rendered as text, so a string loses its quotes and a
number or boolean keeps its literal form. `invoke_application_command` takes the options as a
JSON string because uniffi has no JSON type, and returns the response body as compact JSON; an
unparseable string maps to `CoreError::InvalidState`.

`DiscordClientService` gained `applicationCommands(guild:)` and
`invokeApplicationCommand(_:guild:channel:options:)` with throwing defaults, and
`CoreDiscordClient` merges the guild and global lists per application, de-duplicates by id
and sorts by name. The composer has an entry point: `SlashCommandAutocomplete` recognises a
token only when the slash opens the buffer and the caret stays in the first word, so a slash
mid-message never opens the list; suggestions are chat-input commands only, prefix matches
before substring matches, capped at eight, and the highlighted row survives a narrowing
query. `SlashCommandChoice.of` opens a form when the command has required options and sends
it straight away otherwise. `ChatView` inserts `/name ` and then either presents
`SlashCommandFormView` — one field per required option, a choice list as a picker, a boolean
as a toggle and everything else as a text field, with Send disabled until every field has a
value — or invokes the command and clears the composer on success. `AppModel` caches the
list per guild in `applicationCommandsByGuild` and surfaces failures through `commandError`,
which the next success clears.

The interaction response body is classified by `InteractionResponse` and rendered as a notice
above the composer; see [interaction responses](#interaction-responses-2026-11-18). The real
client lists commands because `CoreDiscordClient.applicationIDs` reads
`AccountProjection.applicationIds`, which the core fills from READY and from the
application-command gateway events; the list is empty only until the gateway has named an
application. `MockDiscordClient` seeds two
chat-input commands, records the last accepted invocation and rejects an unknown command or
a missing required option. `SlashCommandTests` covers the token, the filtering, the form
fields, the options JSON, the mock round-trip, the cache and the error path; the list and the
form have not been checked visually, and nothing here was verified against a live account.

## Interaction responses (2026-11-18)

`InteractionResponse.parse` classifies one `POST /interactions` callback body by its `type`:
4 and 7 are a message carrying the content, the embed count and the ephemeral flag 64, 5 and 6
a deferral, 8 an autocomplete result and 9 a modal with its title. An empty body returns
`nil`; anything else, including a body that is not JSON, is `.unknown`.

`AppModel.applyInteractionResponse` renders only what the gateway will not deliver. An
ephemeral message becomes an `InteractionNotice` holding the channel, the text and the
ephemeral flag, with a placeholder when the body carried only embeds; a modal becomes a notice
that the command opened a form this build cannot display. A non-ephemeral message arrives
through the gateway, so it is not duplicated, and a deferral, an autocomplete result or an
unknown body clears the notice. `AppModel` also clears it on channel change and on reset.

`ChatView` draws the notice above the composer, only in the channel the command ran in: an
eye-slash icon and an "Only you can see this" line for the ephemeral case, an info icon
otherwise, with the text selectable and a dismiss button. `InteractionResponseTests` covers the
classification of every callback type, the ephemeral flag, the empty and malformed bodies and
the notice mapping; the banner has not been checked visually, and nothing here was verified
against a live account.

## Rich Presence (2026-11-18)

`pc_account::Activity` kept only kind, name, state and details, so images, elapsed time,
party size, buttons and the stream URL were dropped at parse time. It now carries `url`,
`emoji`, `assets`, `timestamps`, `party` and `buttons`, parsed tolerantly: a sub-object that
is not an object leaves the field absent instead of failing the activity, a button missing
its label or url is skipped, and timestamps accept a numeric string as well as a number.

`pc-ffi` mirrors the five sub-records as `ActivityEmojiView`, `ActivityAssetsView`,
`ActivityTimestampsView`, `ActivityPartyView` and `ActivityButtonView`, and adds
`ActivityView` to `AccountUser` as `activity_views`. The existing `activities: Vec<String>`
rendering is unchanged and both lists are built from the same filter, so they stay
index-aligned.

The app maps the views into `RichActivity`, excluding kind 4 so a custom status keeps its
plain status line. The profile card draws each activity as a block: the large image through
the media pipeline with the emoji or a placeholder as fallback, the name, `details`, `state`,
the party line as `2 of 5`, a ticking timer — a one-second `TimelineView` for a running
activity, `… left` or `Ended` when it also carries an end — and the buttons as links
routed through the existing URL policy. The small image and its text are carried but not
drawn. The member row shows the activity name as a truncated secondary line.
`MockDiscordClient` seeds one full activity and one bare one. `RichPresenceTests` covers the
projection of every field, the custom-status exclusion, the empty optionals, the placeholder
fallback, the timer text, the party line, the summary and the seeds; the card and the row
have not been checked visually, and nothing here was verified against a live account.

## Voice speaking state (2026-11-18)

`pc_account::VoiceState` gained `speaking` and `speaking_soundboard`, filled from the
gateway's `SPEAKING` event: bit 0 of the bitfield sets the microphone flag, bit 1 the
soundboard flag, and a zero payload clears both. The event carries no channel, so it only
refreshes an existing record and never creates one. A voice state update that moves a user
to another channel clears both flags, because a stale indicator on a user who left is wrong,
and leaving voice drops the entry with the flags. `VoiceStateView` carries both fields.

The app reads them: `VoiceParticipant` carries `speaking` and `speakingSoundboard`,
projected from `VoiceStateView` through a static mapper. `VoiceConnectionPanel` rings a
speaking participant's name in the accent colour and marks a soundboard sound with its own
accent icon; both indicators are drawn outside the row's bounds, so a row keeps its height
as people start and stop talking. `VoiceController` polls the roster once a second while a
call is live so the indicator follows the gateway, and cancels that timer in `stop()`. The
`pc-account` tests cover the bit mapping, the zero payload, the event for a user without a
voice state, the payload without a user id, the channel move and the leave; nothing here was
verified against a live account, and the panel has not been checked visually.

## Announcement channels (2026-11-18)

`pc-model` carries `FollowedChannel { channel_id, webhook_id }`, and `pc-http` adds two
calls:

| Action | Route | Validation |
|---|---|---|
| Publish a message | `POST /channels/{channel}/messages/{message}/crosspost` | non-zero channel and message |
| Follow a channel | `POST /channels/{channel}/followers` | non-zero channel and target, target differs from the source |

Crossposting sends no body. Following sends `webhook_channel_id` as a string. A zero id is
`Error::InvalidId` and following a channel into itself is `Error::InvalidChannelSettings`,
both before the transport. `pc-ffi` exposes `crosspost_message`, returning the projected
`MessageView`, and `follow_announcement_channel`, returning
`FollowedChannelView { channel_id, webhook_id }`.

`DiscordClientService` gained `crosspostMessage(channel:message:)` and
`followAnnouncementChannel(channel:webhookChannel:)` with throwing defaults, and
`CoreDiscordClient` maps both. The app's `Message` gained `MessageFlags.crossposted` (bit 0)
and `isCrossposted`, so a published message is recognisable from its flags alone.
`AppModel.crosspostMessage` rejects a zero message or channel id, folds the confirmed row
into its timeline through `receive` and surfaces failures through `announcementError`, which
the next success clears; `followAnnouncementChannel` rejects a zero id and a self-follow the
same way and records the result in `followedChannels`, keyed by source channel.
`MockDiscordClient` sets the flag on the seeded row and records the follow.

Publishing is a message context-menu entry: **Publish** appears only when the selected
channel is an announcement channel and the current user holds `MANAGE_MESSAGES` there, and
it is disabled with an "Already published" help once the message carries the `CROSSPOSTED`
flag. Following is a channel-header entry: the header pill's context menu offers
**Follow…** under the same permission, opening `FollowAnnouncementView`, which lists the
guild's text channels in sidebar order with the source channel excluded, disables **Follow**
until a target is chosen and reports `announcementError` inline. `AnnouncementTests` covers
the mock round-trip, the rejections, the timeline fold, the follow record, the error path
and the protocol defaults; the menu and the sheet have not been checked visually, and
nothing here was verified against a live account.

## Guild discovery (2026-11-18)

`pc_http::GuildDiscovery` carries the guild id, an optional primary category, the keywords,
`emoji_discoverable` and the custom-browse fields (enabled flag, description, two colours,
banner and an emoji with its id, name and animated flag). `DiscoveryCategory { id, name,
is_primary }` is one listing, and `DiscoveryGuild` carries the id, name, icon hash, description,
member and presence counts, the verified and partnered flags and an optional primary category.

`pc-http` adds four reads:

| Action | Route | Validation |
|---|---|---|
| Guild metadata | `GET /guilds/{guild}/discovery` | non-zero guild; a 404 reads as absent |
| Guild categories | `GET /guilds/{guild}/discovery/categories` | non-zero guild |
| Category guilds | `GET /discovery/guilds?category_id=…` with optional `offset` and `limit` | non-zero category, limit 1–24 |
| Listing eligibility | `GET /guilds/{guild}/discovery/valid-terminal` | non-zero guild; reads a boolean body |

A zero guild or category id is `Error::InvalidId` and a limit outside 1..=24 is
`Error::InvalidChannelSettings`, both before the transport. A guild that is not listed returns
no metadata rather than an error, because that is the normal state.

`pc-ffi` exposes `guild_discovery`, `guild_discovery_categories`, `discovery_guilds` and
`guild_discovery_valid`, projecting `GuildDiscoveryView`, `DiscoveryCategoryView` and
`DiscoveryGuildView`.

`DiscordClientService` gained the four methods with throwing defaults, and `CoreDiscordClient`
maps the records into the app's `GuildDiscovery`, `DiscoveryCategory` and `DiscoveryGuild`.
`AppModel` caches the metadata in `guildDiscoveryByGuild`, the eligibility flag in
`guildDiscoveryEligibility`, the categories in `discoveryCategoriesByGuild` and each category's
page in `discoveryGuildsByCategory`, and surfaces failures through `discoveryError`.
`discoveryGuilds(for:)` reads the first page at the 24-row page size and marks a category
exhausted when the page comes back short; `loadMoreDiscoveryGuilds(for:)` appends the next page
at the recorded offset, drops ids it already holds and ends the list on a short page;
`discoveryHasMore(_:)` answers false for a category that was never read.

The server menu opens **Discovery…**. The sheet reads the guild's own metadata and its
categories on every open and shows a Listed/Not listed badge next to an Eligible/Not eligible
badge, the custom-browse description and the keywords. Below that, a category column sits on the
left and the selected category's guilds on the right, each row with an initials tile, the name,
Verified and Partnered badges, the member and online counts and the description. A full page
offers **Load More**; a category with no rows, a guild listed nowhere and a failed read each
have their own message, and a failure offers **Try Again**. `GuildDiscoveryTests` covers the
wire contracts, the 404 mapping, the validation, the projection, the paging and the exhaustion;
the sheet has not been checked visually, and nothing here was verified against a live account.
