# Display name styles

A Nitro display name style paints a user's name with a font, an effect and one
to four colours. Discord sends it on the user object, so it arrives with every
user the client already reads.

**Status: implemented, offline-tested, not verified against a live account.**
The wire shape and the effect IDs are read from the official client's
behaviour, not from a captured session. The rendering was never seen — screen
capture is unavailable in this environment.

## Wire shape

```json
{
  "id": "2",
  "username": "styled",
  "display_name_styles": {
    "font_id": 3,
    "effect_id": 2,
    "colors": [16711680, 65280]
  }
}
```

`display_name_styles` is unofficial: it is not in Discord's published user
object. It is read the way the official client reads it, from user and member
objects.

## Layers

| Layer | Type | Behaviour |
|---|---|---|
| `pc-model` | `User.display_name_styles: Option<NameStyle>` | `lenient::opt`, so a malformed object is dropped instead of failing the whole user |
| `pc-account` | `User.name_style: Option<NameStyle>` | filled in `user()`, so READY, `USER_UPDATE` and `PRESENCE_UPDATE` carry it |
| `pc-ffi` | `MessageAuthor.name_style: Option<NameStyleView>` | projected from the message author's `display_name_styles` |
| `pc-ffi` | `AccountUser.name_style: Option<NameStyleView>` | effect as a uniffi enum |
| Swift | `User.nameStyle: NameStyle?` | mapped by `CoreDiscordClient.nameStyle(_:)` |
| SwiftUI | `StyledName` | paints the name in the profile card and the member list |

## Validation

A style is kept only when it carries one to four colours, each a real
`0xRRGGBB` value (`<= 0xFFFFFF`). A style with no colour, more than four, or a
value above `0xFFFFFF` is dropped entirely, so the name keeps its role colour
rather than being painted with a broken gradient. A negative colour is dropped
by the same rule.

A partial payload never clears a known style: `PRESENCE_UPDATE` carrying
`{"display_name_styles":{"effect_id":2}}` leaves the font and colours untouched,
so the name does not flicker.

## Effects

| ID | Effect |
|---|---|
| 0, 1 | `solid` |
| 2 | `gradient` |
| 3 | `neon` |
| 4 | `toon` |
| 5 | `pop` |
| 6 | `glow` |
| 7 | `prism` |
| 8 | `gummy` |
| anything else | `solid` |

An unknown effect ID keeps the colours and draws them as a solid name, so an
effect Discord adds later degrades instead of disappearing.

## Rendering

`StyledName` paints the name with a `LinearGradient` when the effect is not
`solid` and there is more than one colour; otherwise it paints the first colour
as a solid. With no style it falls back to the role colour, which is what the
name used before this change.

The gradient is a `foregroundStyle`, so it never changes the text's layout: a
styled name occupies exactly the box an unstyled one did.

Applied in the profile card, the member list and the message row's author name.
The mention autocomplete and the search results still paint the role colour.

A message row gets the style from `MessageAuthor.name_style`, which the core
projects from the author's `display_name_styles` through the same validation the
account path uses: a style with no colour, more than four, or a colour past
`0xRRGGBB` is dropped rather than drawn as a broken gradient. The reply line
above a message cannot carry one, because `ReplyView` only knows the author's id
and name.

## Not covered

- The font ID is projected but never applied: every style renders in the
  surrounding font.
- `neon`, `toon`, `pop`, `glow`, `prism` and `gummy` are drawn as a plain
  gradient. Their real treatments (outline, shadow, layered fill) are not
  implemented.
- No user preference to hide name styles.
- Nothing was checked against a live account, and the rendering was never seen.
