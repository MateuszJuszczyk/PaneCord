# Guild preview

`GET /guilds/{guild}/preview` is the only way to look at a server before joining it. Discord
answers it for a guild the account is not in, as long as the guild is discoverable, and
answers 404 for one that is not — the same status it uses for a guild that does not exist, so
the two are not distinguishable from here.

## Core

`core/crates/pc-http/src/guild_preview.rs`

```rust
pub struct PreviewEmoji { id: Option<Snowflake>, name: Option<String>, animated: bool, available: bool }
pub struct PreviewSticker { id: Snowflake, name: String, description: Option<String>,
                            tags: Option<String>, format_type: Option<u64>, available: bool }
pub struct GuildPreview {
    id: Snowflake, name: String,
    icon: Option<String>, splash: Option<String>, discovery_splash: Option<String>,
    description: Option<String>, features: Vec<String>,
    emojis: Vec<PreviewEmoji>, stickers: Vec<PreviewSticker>,
    approximate_member_count: Option<u64>, approximate_presence_count: Option<u64>,
}

impl HttpClient {
    pub async fn guild_preview(&self, guild: u64) -> Result<Option<GuildPreview>, Error>;
}
```

- A zero guild is `Error::InvalidId` before the transport.
- 404 is `Ok(None)`; any other status is the usual `Error::Http`.
- A body without an `id` or a `name` is `Error::InvalidResponse`, because neither can be
  defaulted into something renderable.
- A sticker without an id or a name is skipped rather than failing the read. An emoji is
  never skipped: a unicode emoji in the same array carries no id, and that is normal.
- Every optional field stays `None` when the key is absent, so a count Discord did not report
  is not shown as zero.

## Bridge

`core/crates/pc-ffi/src/guild_preview.rs` projects the same shape as `GuildPreviewView`,
`PreviewEmojiView` and `PreviewStickerView`, and exports
`guild_preview(guild: u64) -> Result<Option<GuildPreviewView>, CoreError>`.

## App

- `GuildPreview` in `Models/GuildPreview.swift` adds `counts`, `initials` and
  `notableFeatures`. The last one maps Discord's long feature list onto the handful a member
  would recognise, so the sheet does not print internal flags.
- `AppModel.guildPreview(for:)` caches into `guildPreviews`, records a nil answer in
  `guildPreviewUnavailable` so the sheet can say so instead of spinning, and reports failures
  through `discoveryError`.
- `GuildPreviewSheet` is opened from a row of the discovery browser. It shows the initials
  tile, the name, the counts, the description, the notable features as chips, the emoji and
  the stickers with their format.

## Not covered

- **Nothing was verified against a live account.** The route, the projection and the error
  mapping are exercised only against fake transports and the mock client.
- **The sheet was never seen on screen.** Screen capture is unavailable in this environment,
  so the layout, the chip wrapping and the emoji line are unconfirmed by eye.
- **Joining from the preview is not implemented.** Discord's client joins a discoverable guild
  through a route that is not in the public documentation, so the sheet is read-only and
  joining still needs an invite.
- **The icon, splash and discovery splash are hashes, not URLs.** The sheet shows the initials
  tile instead of fetching an image, because the app has no CDN image loader for a guild it is
  not in.
- **`features` is passed through unfiltered** to the model; only `notableFeatures` narrows it.
