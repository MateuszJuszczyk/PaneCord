# Emoji and sticker picker

Updated 2026-11-17. The composer can now send a server's custom emoji and stickers.
Implemented and covered by offline tests; no route below was exercised against a
live account in this batch.

## Transport (`pc-http`)

| Action | Route | Notes |
|---|---|---|
| Guild emoji | `GET /guilds/{id}/emojis` | Unavailable emoji are kept so the picker can disable them |
| Guild stickers | `GET /guilds/{id}/stickers` | Unavailable stickers are dropped: Discord rejects sending them |
| Send sticker | `POST /channels/{id}/messages` with `sticker_ids` | No `content`; Discord rejects content alongside a sticker |

`send_sticker` sends `{"sticker_ids":["<id>"],"nonce":…,"enforce_nonce":true}` through
the same authenticated, rate-limited client as `send_message`.

## Model (`pc-model`)

`GuildEmoji { id, name, animated, available, managed }` with `token()` returning
`<:name:id>` or `<a:name:id>`. `Sticker { id, name, description, tags, format_type,
available, guild_id }`. A missing `available` field means usable, matching Discord's
default for a present emoji.

## Bridge (`pc-ffi`)

`GuildEmojiView { id, name, animated, available, url, token }` is new; `StickerView`
is reused from message projection. `guild_emojis`, `guild_stickers` and
`send_sticker` follow the existing spawn-and-project pattern, so a sent sticker
returns the projected `MessageView` and the gateway echo reconciles it.

The token is produced by the core so the wire format has one owner. `url` is `None`
for an unavailable emoji, which keeps the picker from requesting a dead CDN asset.

## App (`PaneCordKit`)

- `CustomEmoji` gained `available` and a `token` computed property.
- `EmojiPickerModel` loads one guild's emoji and stickers concurrently, caches the
  last 8 guilds, cancels the previous load on a guild switch and drops a late result
  for another guild. A failed load leaves the contents empty so the next call retries.
- `EmojiPickerView` is a popover on the composer's emoji button with a search field
  and Emoji/Stickers tabs. Emoji insert their token at the caret; stickers send
  immediately. Unavailable emoji stay visible at reduced opacity and are disabled.
- `ComposerInput.insert` replaces the selection (or appends when the stored caret is
  stale) and refuses an insertion that would exceed Discord's 2 000-character limit,
  so the picker cannot create an unsendable draft.
- `ChannelTimeline.sendSticker` commits an optimistic sticker message, then replaces
  it with the server copy. `retry(nonce:)` replays a failed sticker as a sticker
  instead of sending an empty message.

The existing draft-only "convert typed custom emoji to image links" action moved
into the picker footer, so one button owns both emoji tools.

## Known gaps

- No Unicode emoji picker: the system Character Viewer still inserts them, and the
  renderer already draws them.
- No GIF picker (needs a Tenor key) and no sticker packs or Nitro-only stickers.
- Lottie stickers have no image and render as a name placeholder.
- No emoji or sticker management (upload, rename, delete) and no `MANAGE_EXPRESSIONS`
  permission checks.
- The picker is not visually verified in this batch; only the offline tests ran.
