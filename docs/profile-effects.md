# Profile effects

A profile effect is the animated artwork Discord paints behind a user's profile
card. PaneCord reads the equipped effect, fetches its catalog artwork and draws
the layers as a still backdrop. Nothing here is verified against a live account.

## Wire shape

`GET /users/{id}/profile` carries the equipped effect in two places:

```json
{
  "collectibles": [
    { "sku_id": "20", "type": 1, "expires_at": null }
  ],
  "profile_effect": { "id": "20", "expires_at": null }
}
```

`collectibles` is the current field; `profile_effect` is the legacy one. The
collectibles list wins when both are present, so a stale legacy id cannot
override a newer equipped effect. `UserProfileResponse::profile_effect_sku()`
implements that precedence and returns `None` when neither field names a SKU.

`type` is the collectible kind. Only `1` is a profile effect; other kinds are
ignored.

## Catalog

`GET /collectibles-products/{sku}` returns the artwork:

```json
{
  "sku_id": "20",
  "items": [
    {
      "type": 1,
      "asset": "",
      "effects": [
        {
          "src": "https://cdn.discordapp.com/assets/content/abc.png",
          "z": 0,
          "start": 0,
          "duration": 3000,
          "loopDelay": 0,
          "loop": true,
          "position": { "x": 0, "y": 0 },
          "size": { "width": 450, "height": 880 }
        }
      ]
    }
  ]
}
```

`decode_effect` picks the item whose `type` is `1`, keeps at most
`MAX_EFFECT_LAYERS` (8) layers, resolves `randomizedSources` with one shared
index so a multi-layer effect stays coherent, drops layers whose `src` fails
validation, and sorts the survivors by `z`.

A `403` or `404` from the catalog route is not an error: the account does not
own the product, so `profile_effect` returns `Ok(None)` and the card draws no
backdrop.

## Layer source validation

`effect_asset` accepts only Discord's own artwork hosts:

- `https://cdn.discordapp.com/assets/content/…`
- `https://media.discordapp.net/assets/content/…`

The path after `/assets/content/` must be at most 128 bytes of alphanumerics,
`_`, `-` and `.`, must not contain `..`, and has its `.png` suffix stripped. The
result is normalised to the `cdn.discordapp.com` host, so a `media.` source and a
`cdn.` source for the same asset produce one URL and one cache entry.

Anything else — a foreign host, `http`, a query string, a traversal segment — is
rejected and the layer is dropped rather than drawn as a broken image.

## Canvas

Layers are authored on a 450 × 880 canvas (`EFFECT_CANVAS`, exported to Swift as
`EFFECT_CANVAS_WIDTH` / `EFFECT_CANVAS_HEIGHT`). `ProfileEffectBackdrop` scales
by `max(width / 450, height / 880)` and offsets each layer by its authored `x`
and `y`, so the artwork covers the card instead of letterboxing inside it.

## What is drawn

`ProfileEffectBackdrop` paints every catalog layer with `RemoteImage(animated: false)`,
back to front, at the moment `ProfileEffectTimeline` says it is on screen. It
takes no hit test and is hidden from VoiceOver: the effect is decoration, and the
card's own text already carries the information.

`ProfileEffectTimeline` is the part that decides *when*. Each layer carries a
start offset, a duration, a loop delay and a loop flag, and the timeline answers
one question per layer: is it visible `elapsed` milliseconds in. A layer with no
duration is a still image that appears at its start and stays. A layer with a
duration stops at its end unless it loops, in which case it repeats on a period
of its duration plus its delay. Negative offsets are clamped to zero rather than
inverting the window.

The backdrop drives that from a `TimelineView(.animation)` and applies an
`opacity` per layer, so a layer outside its window keeps its image loaded and is
drawn transparent instead of being removed and re-fetched when it comes back. An
effect whose layers all have zero duration and zero start needs no timeline at
all, and `isAnimated` skips the `TimelineView` for it.

The backdrop sits behind the card body, so the profile text stays legible over
it.

A person can also pick an effect for a user on this Mac only, including images of their own, which
do play. See [local cosmetics](local-cosmetics.md).

## What is not drawn

- **Frame stepping.** A layer's own artwork is drawn as a still image
  (`animated: false`), so an APNG layer shows its first frame for the whole of
  its window. The timeline decides *which* layers are on screen and when; it does
  not step inside one layer's animation.
- **Hover and click effects.** Discord plays some effects on hover; PaneCord
  does not.
- **Frames.** Profile frames are a different collectible kind (`type: 3`) and are
  not read at all.
- **The effect in the member list or message rows.** Only the profile card draws
  it.

## Caching

`AppModel.loadProfileEffect(_:)` caches per SKU, including the `nil` answer, so a
user with no effect costs one request. A failed lookup is not cached, so a
transient error does not pin the card to "no effect" for the session. The cache
is cleared with the rest of the session state on sign-out.

## Tests

Rust: `pc-http` covers the catalog decode, the layer ordering, the source
validation and the `403`/`404` path; `pc-ffi` covers the projection and the
canvas constants.

Swift: `ProfileEffectTests` covers the view-to-model projection, dropping a layer
with unusable artwork, dropping an effect with no surviving layer, the omitted
size, the canvas, and the cache including the uncached failure.

The UI was never visually verified — screen capture is unavailable in this
environment — so the backdrop's scale and offsets are unconfirmed.
