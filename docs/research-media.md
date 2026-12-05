# Media in messages: research

As of 2026-11-09. Sources:
- [message](https://docs.discord.food/resources/message)
- [reference](https://docs.discord.food/reference)
- [sticker](https://docs.discord.food/resources/sticker)
- [emoji](https://docs.discord.food/resources/emoji)
- [cloud-uploads](https://docs.discord.food/topics/cloud-uploads)
- [components](https://docs.discord.food/resources/components)

Markers: **[U]** = undocumented; the behaviour has to be measured in the official client or on real payloads. **[S]** = comes from a page summary; verify before use.

## Attachments
- Fields: `id`, `filename`, `title?`, `description?` (alt), `content_type?`, `size`, `url`, `proxy_url`, `width?`, `height?`, `placeholder?` (thumbhash), `placeholder_version?`, `duration_secs?`, `waveform?` (base64), `flags?`.
- `proxy_url` works only for images and video with known `width`/`height`. Otherwise it returns 415.
- Flags:

  | Flag | Bit |
  |---|---|
  | `IS_CLIP` | 1<<0 |
  | `IS_THUMBNAIL` | 1<<1 |
  | `IS_REMIX` | 1<<2 |
  | **`IS_SPOILER`** | **1<<3** |
  | `CONTAINS_EXPLICIT_MEDIA` | 1<<4 |
  | **`IS_ANIMATED`** | **1<<5** |
- A spoiler is recognised by the flag. The `SPOILER_` filename prefix is **[U]**.

## CDN and media proxy
- Hosts:
  - `cdn.discordapp.com`: the original,
  - `media.discordapp.net`: the same paths, with `width`, `height`, `format`, `quality` transformations,
  - `images-ext-*.discordapp.net`: image proxy for external embeds.
- **Signed URLs:** the `ex` (expiry, hex), `is` (issued) and `hm` (signature) parameters, valid for about 14 days. They apply only to attachments. Avatars, emoji and stickers do not expire.
- **Refreshing:** `POST /api/v9/attachments/refresh-urls` with `{"attachment_urls": [...]}` (1–50 URLs) returns `{"refreshed_urls": [{"original","refreshed"}]}`. We use it on a 403 response or after expiry.
- **Static images** (avatar, icon, emoji): parameters `size` (power of two, 16–4096), `quality` (`lossless`/`high`/`low`), `animated=true` (WebP). A hash starting with `a_` means an animated version. **[S]**

## Emoji and stickers
- Emoji in content: `<:name:id>` (static), `<a:name:id>` (animated).
- Emoji URL: `https://cdn.discordapp.com/emojis/{id}.webp?size=48`, with an extra `&animated=true` for animated ones.
- Unicode emoji: the official desktop client draws Twemoji. On macOS we use the system ones.
- Stickers: `sticker_items` (`id`, `name`, `format_type`).

  | Format | Value | URL |
  |---|---|---|
  | PNG | 1 | `cdn…/stickers/{id}.png` |
  | APNG | 2 | `cdn…/stickers/{id}.png` |
  | LOTTIE | 3 | JSON, we render it later |
  | GIF | 4 | `media.discordapp.net/stickers/{id}.gif` |

## Embeds
- Fields:
  - `title`, `type`, `description` (markdown), `url`, `timestamp`, `color`,
  - `footer{text, icon_url, proxy_icon_url}`,
  - `image` / `thumbnail` / `video` as `{url, proxy_url, width, height, content_type, placeholder}`,
  - `provider{name, url}`, `author{name, url, icon_url, proxy_icon_url}`,
  - `fields[{name, value, inline}]` (max 25).
- **We render by the fields present, not by `type`.** The documentation explicitly says the types are loosely defined.
- Types: `rich`, `image`, `video`, `gifv` (an animated GIF as video: `video.url`, looped without sound), `link`, `article`, `poll_result`, `auto_moderation_message`.
- Embeds with the same `url` are deduplicated. Extra images from the duplicates form a grid in the first embed.
- **Link embeds usually arrive in `MESSAGE_UPDATE`** after `MESSAGE_CREATE`. This is because the proxy expands the link asynchronously. That is why `MESSAGE_UPDATE` has to update the view.
- The message flag `SUPPRESS_EMBEDS` (1<<2) turns embeds off.
- **[U] Rules of the official client,** adopted by us as assumptions:
  - a colour bar on the left,
  - a message that is just a URL with an embed of type `image` or `gifv` shows only the media, without text,
  - a video with a thumbnail (YouTube) shows the thumbnail with a play button that opens the link,
  - maximum sizes: about 400×300 for images in embeds and 550×350 for attachment previews,
  - the `thumbnail` of `rich`/`article`/`link` embeds is displayed in the top right corner (about 80×80).

## Reactions, replies, forwards
- Reaction: `count`, `count_details{normal, burst}`, `me`, `me_burst`, `emoji{id?, name?, animated?}`, `burst_colors`.
- Reply: `message_reference.type = 0`. We distinguish the state of `referenced_message` like this:
  - present: we show the quote,
  - `null`: the original was deleted,
  - field missing: unknown state.
- Forward: `message_reference.type = 1` + `message_snapshots[0].message` (`content`, `attachments`, `embeds`, `sticker_items`, `timestamp`).

## System and special messages
- Type 7 USER_JOIN: the text is chosen from 13 variants by `timestamp_ms % 13`.
- Types 24 (automod) and 46 (poll result): we render `embeds[0]`.
- **Voice messages:** the `IS_VOICE_MESSAGE` flag (1<<13) and a single `audio/ogg` (Opus) attachment with `duration_secs` and `waveform`. AVFoundation does not decode Opus, so playback will be added later. For now we show the waveform and the duration.
- **Components v2:** flag 1<<15 makes `content` and `embeds` stop working. Types:

  | Type | Component |
  |---|---|
  | 17 | CONTAINER (`accent_color`) |
  | 10 | TEXT_DISPLAY (markdown) |
  | 9 | SECTION (+ `accessory`) |
  | 11 | THUMBNAIL |
  | 12 | MEDIA_GALLERY |
  | 13 | FILE (`attachment://name`) |
  | 14 | SEPARATOR |
  | 1 | ACTION_ROW |
  | 2 | BUTTON |

  Unknown types are skipped.

## To measure on real payloads
The behaviour of embeds for Tenor and YouTube links, a bare image URL, and a message that is only a link. Also whether `gifv.video.url` is always MP4.
