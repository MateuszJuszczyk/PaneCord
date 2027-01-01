# Server webhooks

A webhook could previously be created and deleted only in the channel where it was made.
There was no list of a whole server's webhooks and no way to rename a webhook or move it
to another channel; the only option was to delete it and create it again, which changed
the token.

This batch adds the two missing Discord routes and a server sheet on top of them.

## Core (`pc-http`)

```rust
pub struct Webhook {
    pub id: Snowflake,
    pub name: Option<String>,
    pub channel_id: Option<Snowflake>,
    /// Set on the guild-wide list, where a webhook may belong to any channel.
    pub guild_id: Option<Snowflake>,
    pub token: Option<String>,
    pub avatar: Option<String>,
    pub user: Option<pc_model::User>,
    pub application_id: Option<Snowflake>,
}

pub async fn guild_webhooks(&self, guild: u64) -> Result<Vec<Webhook>, Error>
pub async fn modify_webhook(
    &self,
    webhook: u64,
    name: Option<String>,
    channel: Option<u64>,
    avatar: Option<String>,
) -> Result<Webhook, Error>
```

`guild_webhooks` is `GET /guilds/{guild}/webhooks`. `modify_webhook` is
`PATCH /webhooks/{webhook}` and sends only the fields that were given; a missing field
means "leave unchanged", not "clear". `channel_id` goes as a string, because that is how
Discord accepts identifiers in this body.

Validation before transport:

| Input | Result |
|---|---|
| `guild == 0` | `Error::InvalidId` |
| `webhook == 0` | `Error::InvalidId` |
| `channel == Some(0)` | `Error::InvalidId` |
| `name == Some("")` after trimming | `Error::InvalidName` |
| `name` longer than 80 characters | `Error::InvalidName` |
| `avatar == Some("")` | `Error::InvalidImage` |
| all three fields empty | `Error::InvalidName` |

The last row exists so that a `PATCH` with an empty body is never sent: Discord answers it
with an error, and the client would have nothing to show.

## Bridge (`pc-ffi`)

```rust
pub struct WebhookView {
    pub id: u64,
    pub name: String,
    pub channel_id: u64,
    pub guild_id: Option<u64>,
    pub token: Option<String>,
    pub avatar_url: Option<String>,
    pub user: Option<AccountUser>,
    pub application_id: Option<u64>,
}

pub async fn guild_webhooks(&self, guild: u64) -> Result<Vec<WebhookView>, CoreError>
pub async fn modify_webhook(
    &self,
    webhook: u64,
    name: Option<String>,
    channel: Option<u64>,
    avatar: Option<String>,
) -> Result<WebhookView, CoreError>
```

`project_webhook` fills `guild_id` from `Webhook::guild_id`, so the server list and the
channel list differ only in that field.

## App

```swift
// DiscordClientService
func guildWebhooks(guild: Snowflake) async throws -> [Webhook]
func modifyWebhook(_ webhook: Snowflake, name: String?, channel: Snowflake?, avatar: String?) async throws -> Webhook

// AppModel
public private(set) var guildWebhooksByGuild: [Snowflake: [Webhook]]
public func loadGuildWebhooks(guild: Snowflake) async
public func modifyWebhook(_ webhook: Snowflake, guild: Snowflake, name: String?,
                          channel: Snowflake?, avatar: String?) async
```

`Webhook` carries `guildID: Snowflake?`. Both service methods have default implementations
that throw `MessageSearchError.notImplemented`, so every other conformance keeps working
unchanged.

`AppModel.modifyWebhook` replaces the row in `guildWebhooksByGuild` with the core's
response and clears the whole `webhooksByChannel`, because a move invalidates the lists of
both the old and the new channel. The clearing is broader than needed, but the channel
sheet reads the list on every open anyway.

`MockDiscordClient` builds the server list from the lists of all channels and fills
`guildID`. `modifyWebhook` moves a webhook between channels and rejects an unknown channel,
a zero ID and an empty name.

## UI

The new **Webhooks…** sheet in the server menu (`GuildWebhooksView`) lists the webhooks of
all channels, with the channel name under the webhook name. Each row has a pencil that
opens `GuildWebhookEditView` (name plus a target-channel picker) and a trash button with a
confirmation. The token is masked down to its last four characters, with a reveal control.
Revealing shows the whole address, which can be selected. **Copy Webhook URL** and the button beside the token copy
the address and the token without showing them (`WebhookTokenRow`, `WebhookCopyButton`, shared
with the channel's sheet). Neither shows for a webhook without a token, such as a follower.

The name field in the edit sheet goes through `WebhookDraft.validate`, so an empty name and
a name longer than 80 characters are rejected before the service is called. Saving with no
change sends `nil` in both fields, which is a request with no body that the core would not
send anyway.

## What is missing

- **Nothing was checked on a live account.** The routes, the projection and the error
  mapping are exercised only against a transport stub and the mock.
- **The UI is not verified visually.** Screenshots are blocked in this environment, so the
  sheet layout, the widths and the channel picker are unconfirmed beyond compilation.
- **No avatar picker.** `modify_webhook` accepts `avatar` as a data URI, but the sheet never
  sends it; there is no image picker.
- **The token is a credential.** It is carried so the UI can build the webhook URL, and it
  never reaches a log or an error message; it is masked by default in the row.
- **Target channels are text, announcement and forum channels.** Threads and voice
  channels are not offered, because Discord does not accept a webhook there.
- **No creation from the server level.** The server sheet only lists, edits and deletes; a
  new webhook is still created in the channel sheet, because the create route is tied to a
  channel.
