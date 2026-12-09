# Navigation, forum and server administration

Everything here is covered by offline and mock tests only. Nothing was checked against a real
account or on screen.

## What the account may do

- The server menu and the guild rail menu list an administration page only when the account
  holds its permission, and drop a submenu with nothing in it (`ServerAdminSection`).
- Kick, ban, timeout, nickname and role changes also need the account's highest role to rank
  above the target's. The owner outranks everyone and nobody moderates the owner
  (`RoleHierarchy`, fed by `PaneClient::guild_standing`). An unknown standing leaves the
  decision to Discord.

## Channel list

- Dragging a channel or category, or Move Up / Move Down in its menu, sends one
  `PATCH /guilds/{guild}/channels` with only the entries that moved, and rolls back on refusal.
- **Browse Channels**, **Hide Muted Channels** and **Favourites** are kept on this Mac per
  account (`ChannelListPreferences`). Discord's synchronized `hide_muted_channels` and
  channel opt-in flags are neither read nor written.

## Forums and threads

- The post menu covers pin, lock, close, rename, tags, follow, thread notification level and
  mute, and delete. Lock, pin and delete need `MANAGE_THREADS`; the author may also close,
  rename and retag. Discord reports no current notification level for a thread, so the check
  mark shows only a level chosen in this session.
- Pin uses `PATCH /channels/{thread}` with `flags`. Notification settings use the unofficial
  `PATCH /channels/{thread}/thread-members/@me/settings`.
- Channel settings for a forum write guidelines, default reaction, sort order, layout, the
  required-tag flag and default slowmode. The current flags are read first so only
  `REQUIRE_TAG` changes.
- The participant list is requested with `thread_member_lists` in the gateway guild
  subscription (unofficial) and released when the popover closes.
- A link to a thread no listing carried reads it once with `GET /channels/{thread}`. Only a
  thread of that server under a visible, loaded channel opens, and any other navigation made
  meanwhile wins. There is no thread card under a starter message.

## Member list on a return visit

Discord remembers which member rows a session asked for and does not send them again for an
identical request. On a revisit the gateway first asks for rows 100–199, then for 0–99. An
empty range list is not an option: Discord closes the connection with code 4002. Rows named
by `INVALIDATE` are dropped.

## Not done

- No audit-log reason field for kick, ban or timeout.
