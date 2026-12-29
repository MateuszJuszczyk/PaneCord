# Guild notification settings

Every guild carries one settings object per account: the notification level, the mute
state and window, the two mention-suppression flags and the mobile-push switch. PaneCord
reads and writes the guild-wide fields; per-channel overrides live in the same object and
are edited from the channel's own sheet.

## Routes

| Call | Route | Notes |
|---|---|---|
| `read_guild_notifications` | `GET /users/@me/guilds/{guild}/settings` | Returns the whole object, overrides included. |
| `update_guild_notifications` | `PATCH /users/@me/guilds/{guild}/settings` | Body carries only the supplied guild-wide fields. |

The channel override path (`update_channel_notifications`) patches the same route with a
`channel_overrides` object; the two never collide because a guild patch sends no
`channel_overrides` key and a channel patch sends nothing else.

## Types

`pc-http::guild_notifications`:

```rust
pub struct GuildNotificationPatch {
    pub message_notifications: Option<NotificationLevel>,
    pub muted: Option<bool>,
    pub mute_config: Option<ChannelMuteConfig>,
    pub clear_mute_config: bool,
    pub suppress_everyone: Option<bool>,
    pub suppress_roles: Option<bool>,
    pub mobile_push: Option<bool>,
}
impl GuildNotificationPatch { pub fn body(&self) -> Result<serde_json::Value, Error>; }
```

`pc-account::GuildNotificationSettings` gained `mute_config`, `suppress_everyone`,
`suppress_roles` and `mobile_push` alongside the existing `message_notifications`, `muted`
and `channel_overrides`, so a `USER_GUILD_SETTINGS_UPDATE` dispatch fills them.

`pc-ffi::guild_notifications` projects the snapshot as `GuildNotificationSettingsView`:
`known`, the four flags, the level, the window and `channel_override_count`.

## Reading and writing

`read_guild_notifications` hits the route rather than reading the cached snapshot, then
folds the response through `USER_GUILD_SETTINGS_UPDATE` and invalidates the account. That
makes the sheet open on fresh values even for a guild whose settings never arrived over
the gateway. A response whose `guild_id` is not the requested guild is rejected as
`CoreError::InvalidState` instead of being folded in.

`update_guild_notifications` rejects a level above 3 before any transport call, and an
empty patch is refused by `GuildNotificationPatch::body` rather than sent — Discord would
answer with the unchanged object and the caller could not tell a no-op from a success. A
mute window whose `end_time` is empty or carries a control character is refused the same
way. Both map to `Error::InvalidGuildSettings`, which the bridge reports as
`CoreError::InvalidState`.

A guild-level update never touches the channel overrides: the dispatch handler replaces
the override map only when the payload carries a `channel_overrides` array.

## Clearing a stored window

`clear_mute_config` sends `"mute_config": null`, which is the only way to drop a window the
server already holds. Sending `selected_time_window: 0` instead stores a zero-length window
rather than removing the override, so the app no longer does that: `unmuteGuild(_:)` and
`ChannelNotificationsView.useServerDefault()` both pass `clearMuteWindow: true`.

Setting `clear_mute_config` and a `mute_config` in the same patch is refused with
`Error::InvalidGuildSettings` (and `Error::InvalidChannelSettings` at channel level) before
any transport call, because the two instructions contradict each other and the server would
silently pick one. `update_channel_notifications` carries the same flag.

## App surface

`AppModel` caches `guildNotificationsByGuild` plus `guildNotificationError` and
`isLoadingGuildNotifications`. `loadGuildNotifications(guild:)` reads and caches;
`saveGuildNotifications(guild:level:muted:muteWindow:clearMuteWindow:suppressEveryone:suppressRoles:mobilePush:)`
writes only what it is given and caches the result. `muteGuild(_:for:)` and
`unmuteGuild(_:)` are internal conveniences over the same call, because
`ChannelMuteDuration` is a view-level type.

The sheet is `GuildNotificationsView`, opened from **Notification Settings…** in the
server menu. It offers the three guild levels (all messages, mentions only, nothing), a
mute switch with the five windows, the two suppression toggles — disabled while the guild
is not muted, since Discord ignores them otherwise — the mobile-push switch, and a line
saying how many channels carry their own override.

## The account's channel list

The same object holds which channels the account keeps in its list. `pc-account` reads them and
`GuildNotificationSettingsView` carries `opted_in`, `opt_in_channels` and `hide_muted_channels`:

- guild `flags` bit 14: the server uses a chosen list (bit 13: it does not);
- channel override `flags` bit 12: this channel or category is chosen;
- `hide_muted_channels`: muted channels are left out.

The sidebar follows them, so channels hidden in Discord on another device are hidden here too, and
a change there arrives with `USER_GUILD_SETTINGS_UPDATE`. A chosen category lists its channels.
A channel left out this way does not mark its server as unread, and one with a ping is listed until
the ping is read.
PaneCord does not write any of this back: choices made in **Browse Channels** stay on this Mac and
go over Discord's list. The flags are not in Discord's official documentation; they are described
by the community at docs.discord.food.

## Not covered

- Nothing was verified against a live account; the routes are exercised against fake
  transports and the mock client only.
- The sheet was never seen on screen, because screen capture is unavailable in this
  environment.
- The mute-duration titles come from `ChannelMuteDuration`, which is still English-only;
  the rest of the sheet is localized.
- No per-channel override list is shown in this sheet. Of the `flags` bitfields only the
  channel-list bits above are read, and none is written.
- Mobile push is written but never exercised: the app sends no push notifications itself.
