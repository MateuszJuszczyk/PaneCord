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
| One sticker | `GET /stickers/{id}` | Any guild or pack sticker; an unavailable one is still returned |
| Stream preview | `GET /streams/{key}/preview` | `{ url }`, validated against the CDN before it is returned |

`send_sticker` sends `{"sticker_ids":["<id>"],"nonce":…,"enforce_nonce":true}` through
the same authenticated, rate-limited client as `send_message`.

`sticker` rejects a response whose `id` differs from the one asked for, or whose
`name` is empty, with `Error::InvalidResponse`. An unavailable sticker is not an
error: the caller decides whether to offer it.

`stream_preview` takes a stream key of the form `guild:<guild>:<channel>:<user>` or
`call:<channel>:<user>`. `validate_stream_key` requires every id to be a non-zero
`u64`, no extra segments, and at most `MAX_STREAM_KEY` bytes. The returned address
must be `https://cdn.discordapp.com/streams/{key}/…` or
`https://media.discordapp.net/streams/{key}/…` with a 16–128 hex-digit hash;
`stream_preview_url` strips a query string and a `.png` suffix and rejects control
bytes, backslashes and anything longer than `MAX_STREAM_PREVIEW_URL`. A rejected
address is `Error::InvalidResponse`, which the bridge turns into `None` rather than
an error, because a preview is decoration and its absence is not a failure.

## Model (`pc-model`)

`GuildEmoji { id, name, animated, available, managed }` with `token()` returning
`<:name:id>` or `<a:name:id>`. `Sticker { id, name, description, tags, format_type,
available, guild_id }`. A missing `available` field means usable, matching Discord's
default for a present emoji.

## Bridge (`pc-ffi`)

`GuildEmojiView { id, name, animated, available, url, token }` is new; `StickerView`
is reused from message projection. `guild_emojis`, `guild_stickers`, `sticker` and
`send_sticker` follow the existing spawn-and-project pattern, so a sent sticker
returns the projected `MessageView` and the gateway echo reconciles it.
`stream_preview` returns `Option<String>`: `None` covers both a rejected address and
a key the core refuses to send.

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

The message menu’s **React → More Emoji…** opens the same searchable Unicode and
server emoji picker for a reaction. It uses the reaction ranking and loads only
emoji. Successful additions update that ranking through the timeline.

The existing draft-only "convert typed custom emoji to image links" action moved
into the picker footer, so one button owns both emoji tools.

## Known gaps

- The composer's GIF picker shows trending KLIPY results and supports search. Selecting a result sends its link and keeps the text draft and staged attachments.
- GIFs are laid out in two columns at their own shape (`GIFGrid`). Each plays once and then while the pointer is over it; at most three videos play at the same time (`GIFTurns`), because the app has eight playback files in all. A GIF without a picture shows its name. The star is on the picture under the pointer and in its context menu.
- The **Favorite GIFs** tab reads the favorites of the Discord account when the picker opens. The star on a result, or on a GIF in a message while the pointer is over it, changes one favorite on Discord. An uploaded GIF is saved by its link without the signature, and is recognised by its path, as Discord serves it from two hosts. PaneCord checks the settings version and confirms the result. After a conflict or a failed save, use **Refresh from Discord**.
- **On This Mac** keeps previously saved links and supports manual additions. These links remain local to the signed-in account on this Mac.
- Nitro-only stickers are not marked as such.
- Lottie stickers are JSON files that `LottieAnimation` draws with Core Graphics, at about 30 pictures a second. It knows what Discord's own stickers use; text, images, effects and expressions are left out.
- `sticker(_:)` and `streamPreview(key:)` are on the service protocol with no UI
  consumer yet: nothing in the app resolves a lone sticker id, and there is no live
  stream tile to draw a preview in.
- The picker is not visually verified in this batch; only the offline tests ran.
