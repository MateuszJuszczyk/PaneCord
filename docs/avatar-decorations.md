# Avatar decorations

Discord lets an account equip a decoration that is painted around its avatar. PaneCord reads
the equipped decoration and draws it. Nothing else about collectibles is implemented: there are
no nameplates, profile effects, profile frames or name styles.

Nothing here is verified against a live account. The field names come from the reference
implementation and the official web client, not from an observed session.

## Wire shape

`avatar_decoration_data` on a user object:

```json
{ "asset": "a_0123456789abcdef", "sku_id": "7", "expires_at": null }
```

`asset` is a preset hash, not a URL. `a_` marks an animated preset. `expires_at` is seconds
since the Unix epoch, or `null` for a permanent decoration.

The field is unofficial: it is not in Discord's published user object. It is read the way the
official client reads it.

## Where it is read

| Layer | Type | Note |
|---|---|---|
| `pc-model` | `User.avatar_decoration_data: Option<AvatarDecoration>` | `lenient::opt`, so a malformed object is dropped instead of failing the whole user |
| `pc-account` | `User.avatar_decoration: Option<AvatarDecoration>` | read in `user()`, so READY, `USER_UPDATE`, `PRESENCE_UPDATE` and message authors all fill it |
| `pc-ffi` | `AccountUser.avatar_decoration: Option<AvatarDecorationView>` | `asset`, `sku`, `url`, `animated`, `expires_at` |
| Swift | `User.avatarDecoration: AvatarDecoration?` | `asset`, `sku`, `url`, `isAnimated`, `expiresAt` |

## Validation

An asset is accepted only when it is 1..=128 bytes of ASCII alphanumerics and underscores. A
path-like value (`../evil`, `a/b`), a value with a space, an empty value and an over-long value
are all dropped, so a hostile payload can never be turned into a CDN address. A test asserts
each of those cases.

A partial payload — an object with `sku_id` but no `asset` — leaves the decoration that is
already known in place rather than clearing it, so a presence update that omits the asset does
not make a decoration flicker away.

## Rendering

`AvatarView` draws the preset at 1.2x the avatar size, centred, above the avatar and below the
presence dot. The preset is a transparent PNG sized to the ring, so it needs no mask. It is
`allowsHitTesting(false)` and `accessibilityHidden(true)`: the avatar's own label already names
the user, and a decoration is decoration.

A decoration whose `expiresAt` has passed is not drawn, so a stale projection cannot show
artwork the account no longer owns.

## Limitations

- Only avatar decorations. Nameplates, profile effects, profile frames and Nitro name styles are
  not read or drawn.
- No `GET /collectibles-products/{sku}` catalog read, so the shop name and the accessibility
  label of a decoration are not available.
- Animated presets are fetched as a still PNG; the media pipeline does not animate them.
- The decoration is not shown in the member list's compact rows if that row does not use
  `AvatarView`.
- The UI was never visually verified. Screen capture is unavailable in this environment, so the
  1.2x overlay geometry is unconfirmed against a real avatar.
