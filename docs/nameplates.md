# Nameplates

A nameplate is a cosmetic background drawn behind a display name: artwork on the
right, an optional palette tint across the row. Discord sends it on the user
object, so it arrives with every user the client already reads.

**Status: implemented, offline-tested, not verified against a live account.**
The wire shape and the palette names are read from the official client's
behaviour, not from a captured session. The geometry was never seen rendered —
screen capture is unavailable in this environment.

## Wire shape

```json
{
  "id": "2",
  "username": "plated",
  "collectibles": {
    "nameplate": {
      "asset": "nameplates/nameplates_v3/bonsai/",
      "sku_id": "12",
      "label": "Bonsai",
      "palette": "bubble_gum",
      "expires_at": null
    }
  }
}
```

`collectibles` is unofficial: it is not in Discord's published user object. It is
read the way the official client reads it, from user and member objects.

## Layers

| Layer | Type | Behaviour |
|---|---|---|
| `pc-model` | `User.collectibles: Option<Collectibles>` | `lenient::opt`, so a malformed object is dropped instead of failing the whole user |
| `pc-model` | `Collectibles.nameplate: Option<Nameplate>` | `lenient::opt` for the same reason |
| `pc-account` | `User.nameplate: Option<Nameplate>` | filled in `user()`, so READY, `USER_UPDATE`, `PRESENCE_UPDATE` and message authors all carry it |
| `pc-ffi` | `AccountUser.nameplate: Option<NameplateView>` | artwork resolved to CDN addresses |
| Swift | `User.nameplate: Nameplate?` | mapped by `CoreDiscordClient.nameplate(_:)` |
| SwiftUI | `NameplateBackdrop` | drawn behind the display name in `UserProfileView` |

## Validation

`pc_account::valid_nameplate_asset` accepts only a bounded folder path:

- at most `MAX_NAMEPLATE_ASSET` (128) bytes;
- starts with `nameplates/` and ends with `/`;
- at least one folder after the prefix, so `nameplates/` alone names no artwork;
- no empty segment, no `.`, no `..`;
- no control character, and none of `?`, `#`, `%`, `\`, `/` inside a segment.

A nameplate is dropped entirely when the asset fails, when `sku_id` is absent or
not all digits, or when the label exceeds `MAX_NAMEPLATE_LABEL` (256) characters
or contains a control character. The SKU is required because the animated
artwork is keyed by it; a nameplate that could only ever show its still frame is
not projected.

An unknown `palette` keeps the artwork and drops only the tint, so a palette
Discord adds later degrades to a plain nameplate instead of disappearing.

A partial payload never clears a known nameplate: `PRESENCE_UPDATE` carrying
`{"collectibles":{"nameplate":{"sku_id":"12"}}}` leaves the asset, label and
palette untouched, so the nameplate does not flicker.

## Addresses

| Artwork | Address |
|---|---|
| still | `https://cdn.discordapp.com/assets/collectibles/{asset}/static.png` |
| animated | `https://cdn.discordapp.com/media/v1/collectibles-shop/{sku}/animated` |

The asset is appended segment by segment after validation, so a path that could
escape the prefix never becomes a URL. The animated address is absent when the
SKU is 0.

## Palettes

`NameplatePalette` carries the dark and light `0xRRGGBB` tints. `none` draws no
gradient. The values are observed from the official mobile client and are not
verified; they are display-only and never persisted.

`crimson`, `berry`, `sky`, `teal`, `forest`, `bubble_gum`, `violet`, `cobalt`,
`clover`, `lemon`, `white`, `black`, and `none`.

## Rendering

`NameplateBackdrop` draws the artwork right-aligned at row height with a 16:3
width-to-height ratio, over a horizontal gradient that fades from transparent to
30% of the palette tint. Both are decoration: the view takes no hit test and is
hidden from VoiceOver, so the display name keeps its own accessibility label.

A nameplate past `expiresAt` is not drawn, so a stale projection cannot show
artwork the account no longer owns.

The nameplate is drawn in the profile card, behind a message row's author name
and behind a member list row's name. Those are the three surfaces Discord shows
it on.

A message row gets it from `MessageAuthor.nameplate`, which the core projects
from the author's `collectibles.nameplate` through the same validation the
account path uses: an asset that does not sit below `nameplates/`, one with no
folder, or one with no SKU at all is dropped rather than turned into a URL. An
unknown palette keeps the artwork and drops the tint. A nameplate past
`expiresAt` is not drawn.

Both rows pad the name only when a nameplate is present — six points
horizontally in a message row, five in the narrower member row, one vertically in
both — so a name without one keeps the spacing it had. The backdrop is sized by
that padded name, which is why the artwork is right-aligned at the name's height
rather than at the card's.

## Not covered

- The animated artwork is projected but never played: the backdrop requests the
  still image only.
- No hover state, so the animated variant has no trigger.
- No user preference to hide nameplates.
- No `GET /collectibles-products/{sku}` catalog read, so the label is whatever
  the payload carried and the shop name is not resolved.
- Nothing was checked against a live account, and the geometry was never seen
  rendered.
