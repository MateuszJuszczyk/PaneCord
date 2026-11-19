# Invites

An invite is the code that lets someone join a guild or a group DM. PaneCord creates,
lists and revokes them; it does not redeem them here — joining by code is a separate
route (`joinInvite`, see `docs/friends-actions.md`).

## Routes

| Call | Route | Notes |
|---|---|---|
| `create_channel_invite` | `POST /channels/{channel}/invites` | Body `{max_age, max_uses, temporary, unique}`. |
| `channel_invites` | `GET /channels/{channel}/invites` | Every invite pointing at one channel. |
| `guild_invites` | `GET /guilds/{guild}/invites` | Every invite in the guild. Requires `MANAGE_GUILD`. |
| `delete_invite` | `DELETE /invites/{code}` | Revokes by code. |

`max_age` is in seconds and `max_uses` is a count. Zero means "never expires" and
"unlimited" respectively, which is why both are validated as a ceiling rather than a
floor. `unique` asks Discord for a fresh code even when an equivalent invite already
exists; the app always sends `true` so a create never silently returns an old code.

## Types

`pc-http::invites`:

```rust
pub enum InviteError { InvalidInput, Http(Error) }

pub struct ChannelInvite {
    pub code: String,
    pub guild_id: Option<Snowflake>,
    pub channel_id: Snowflake,
    pub inviter: Option<pc_model::User>,
    pub uses: u64,
    pub max_uses: u64,
    pub max_age: u64,
    pub temporary: bool,
    pub created_at: Option<String>,
    pub expires_at: Option<String>,
}
```

`pc-ffi::invites` mirrors it as `ChannelInviteView`, with `guild_id` as `Option<u64>`,
`channel_id` as `u64` and `inviter` as `Option<AccountUser>`. The record derives only
`Clone` and `uniffi::Record`, because `AccountUser` carries neither `Debug` nor
`PartialEq`.

## Reading the payload

An entry is dropped when it has no `code` or no `channel_id`, so a malformed row never
reaches the app as a half-filled invite. `guild_id` is optional because a group-DM invite
has none. `uses`, `max_uses` and `max_age` default to zero and `temporary` to `false` when
the field is absent or the wrong type. `created_at` and `expires_at` are passed through as
the raw strings Discord sent; the app parses them, so an unparseable timestamp reads as
`nil` rather than failing the whole list.

## Validation

`create_channel_invite` rejects a zero channel, a `max_age` above 604 800 seconds (seven
days) and a `max_uses` above 100 before any transport call. `channel_invites` and
`guild_invites` reject a zero id. `delete_invite` reuses the existing invite-code check,
so an empty or malformed code never reaches the network. The FFI maps `InvalidInput` to
`CoreError::InvalidState`; an HTTP failure keeps its own mapping.

## App surface

`AppModel` caches two maps — `invitesByChannel` and `guildInvitesByGuild` — plus
`inviteError` and `isLoadingInvites`. `loadChannelInvites(channel:)` and
`loadGuildInvites(guild:)` replace a cache entry; `createInvite(channel:maxAge:maxUses:temporary:)`
appends to the channel's list; `revokeInvite(_:)` drops the code from both maps, so a
revoked invite disappears from the guild list without a second read. All three clear
`inviteError` on success and set it on failure, and a zero channel or empty code is
rejected before the service is called.

The sheet is `InvitesView`. It opens from the channel's **Invites…** entry, or from the
server menu's **Invites…** for the guild-wide list. Each row shows the `discord.gg` link,
the use count, the expiry sentence, a temporary badge and the inviter, with **Copy** and
**Revoke** buttons. The create form — lifetime menu, use-limit menu, temporary checkbox —
appears only in the channel-scoped sheet, because Discord creates invites on a channel.

`ChannelInvite.expiryText` reads "Never expires", "Expires in 7 days", "Expires in 6
hours" or "Expired", and `usesText` reads "2 of 10 uses" or "2 uses, unlimited". Both are
localized.

## Not covered

- Nothing was verified against a live account; the routes are exercised against fake
  transports and the mock client only.
- The sheet was never seen on screen, because screen capture is unavailable in this
  environment.
- The mock keeps invites in memory for the session and never re-seeds them, so a revoked
  invite stays gone until the app restarts.
- No invite analytics, no `approximate_member_count` / `approximate_presence_count`
  preview, no vanity URL and no target-application (embedded activity) invites are read
  here.
- Revoking is not confirmed against the server's own list; the app trusts the `DELETE`
  and updates its caches locally.
