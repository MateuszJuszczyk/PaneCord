# Rust channel permission foundation (B8)

`pc_account::permissions::Visibility` is `Allowed`, `Denied`, or `Unknown`.
`AccountSnapshot::channel_visibility(guild, channel, user)` and the matching narrow
`AccountState` read calculate VIEW_CHANNEL without fetching data or filtering lists.
Existing `guild_channels` and `guild_channel_listing` behavior is unchanged.
No UI filtering, FFI export, store/hub integration, or network requests are implemented here.

The additive projection fields are `Role.permissions: Option<String>`,
`Guild.owner_id: Option<String>`, `Guild.unavailable: bool`,
`Member.role_ids: Option<Vec<String>>`, and
`GuildChannel.permission_overwrites: Option<Vec<PermissionOverwrite>>`.
An overwrite contains an ID, raw numeric type, and nullable decimal allow/deny strings.
Legacy `Member.roles` remains available; consumers calculating permissions must use
`role_ids`, which distinguishes known empty roles from unloaded roles.
Adding fields can require downstream Rust struct literals to use defaults or supply fields.

The engine handles guild owner, administrator, everyone plus member-role union,
then channel everyone overwrites, combined role overwrites, and member overwrites.
Each stage applies deny before allow. Missing owner, membership, referenced roles,
permission fields, channel type, or overwrite inventory yields Unknown unless an
owner/admin result has already been established. Unavailable guilds and unsupported
channel types yield Unknown. A received channel array is not proof of permission
completeness. No category overwrite inference is performed: Discord channels carry
their own overwrites even when synchronized with a category.

Decimal permission strings retain arbitrary high bits verbatim. Evaluation uses
wrapping decimal accumulation only for the low 64 bits needed by this engine, so
values wider than u64/u128 are safe and do not truncate raw projection data.
Unsigned JSON integer fields are accepted for legacy fixtures; negative, floating,
empty, or malformed values invalidate knownness. This API does not expose a computed
full permission bitfield or claim to calculate permissions other than VIEW_CHANNEL.

Omitted permission-bearing update fields preserve known values; explicit null or
malformed supplied permission fields make them unknown. Supplied role inventories
and overwrite arrays replace previous inventories; individual role events merge
sparse metadata without promoting an unloaded inventory to complete. Member roles
are known only after a valid complete array. READY replaces the projection and
supports guild members plus guild-aligned merged_members (including user_id members).
Guild deletion removes members/channels, channel deletion removes channel metadata,
and unavailable deletion retains raw metadata but gates evaluation until availability
returns. Identity/avatar/nick/icon projection is independent of permission evaluation.

Public and announcement threads use their known non-thread parent's visibility.
A missing parent or malformed parent chain yields Unknown. Private threads return
Denied when their parent is denied; otherwise Unknown. Thread membership and
MANAGE_THREADS access are not yet modeled, including for owners/admins. Integration
must not interpret Unknown as an allow/deny decision. Archived/locked flags are not
visibility evidence. Future integration must project private-thread membership and
access changes before returning definite private-thread visibility.

## Primary source notes

Reviewed 2026-11-12: [Discord permissions](https://docs.discord.com/developers/topics/permissions)
describes variable-width decimal serialization, administrator bypass, and the base/
overwrite calculation order. [Discord threads](https://docs.discord.com/developers/topics/threads)
describes public parent visibility and private membership/manage-thread access.
These official API documents guide the pure algorithm; user-gateway READY shapes
remain partial and synthetic fixtures do not establish live-account completeness.

Validation uses only hand-written synthetic JSON and offline account-crate tests.
No account, Keychain, live cache, application launch, or screenshots are involved.

## The editor in the app

Edit Channel › Permissions… opens `ChannelPermissionsView`. Its logic is in
`ChannelPermissionDraft`, which has no UI and is covered by `ChannelPermissionDraftTests`.

- **Private channel** denies `@everyone` View Channel, and Connect too in voice and stage
  channels. Turning it off returns those bits to neutral. Every other bit is kept.
- **Roles and members** are listed on the left. `@everyone` is always first, also when the
  channel has no overwrite for it; that row is only sent once it holds a permission.
- **Permissions** are grouped into general, text and voice, and limited to what Discord applies
  to the channel kind (`ChannelPermissionGroup`). Bits without a row are never changed by a
  row or by the private switch. "Set All to Neutral" on `@everyone` and removing an entry do
  clear them.
- **Unsaved changes** to all roles and members, removals included, stay in the draft while the
  selection changes. Save sends them all, Reset drops them all, and closing the sheet with
  unsaved changes asks first.
- **Save order:** entries that allow View Channel, then `@everyone`, then the rest and the
  removals. If one step has a refused change, later steps are not sent, so a refused grant
  cannot end in a locked channel. Refused and unsent changes stay pending.
- **Lockout warning:** shown, without blocking, when saving would take View Channel from the
  signed-in member. It needs the member's own roles and a definite answer that they are neither
  owner nor administrator. If either is missing, no warning is shown.
