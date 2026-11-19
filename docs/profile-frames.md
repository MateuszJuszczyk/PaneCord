# Profile frames

A profile frame is the decoration Discord draws around a profile card. PaneCord
reads the equipped frame and decodes its catalog geometry. **It does not draw
the frame**, because the address of the layer artwork is not confirmed. Nothing
here is verified against a live account.

## Wire shape

The equipped frame arrives only in the profile's `collectibles` list — frames
have no legacy field, unlike effects:

```json
{
  "collectibles": [
    { "sku_id": "20", "type": 1, "expires_at": null },
    { "sku_id": "30", "type": 3, "expires_at": null }
  ]
}
```

`type` is the collectible kind: `1` is a profile effect, `3` is a profile frame.
`UserProfileResponse::profile_frame_sku()` returns the first `type: 3` entry with
a non-zero SKU, and `None` otherwise.

## Catalog

The frame comes from the same route as the effect, `GET /collectibles-products/{sku}`:

```json
{
  "sku_id": "30",
  "items": [
    {
      "type": 3,
      "sku_id": "30",
      "label": "Gilded",
      "inner_width": 1200,
      "overflow_top": 40,
      "overflow_bottom": 24,
      "overflow_horizontal": 12,
      "layers": [
        { "id": "1", "type": "staple", "order": "front", "anchor": "top" },
        { "id": "2", "type": "rail", "order": "back", "anchor": "bottom", "responsive": true },
        { "id": "3", "type": "border", "order": "front" }
      ]
    }
  ]
}
```

`decode_frame` picks the item whose `type` is `3` and keeps at most
`MAX_FRAME_LAYERS` (8) layers. A layer is dropped when:

- its `type` is not `staple`, `rail` or `border`;
- its `order` is not `front` or `back`;
- its `anchor` is present but not `top`, `bottom` or `center`;
- its `id` is zero;
- it is a `staple` with a `center` anchor, which has no edge to pin to.

An omitted `anchor` is `center`. A frame with no surviving layer is `None`.

## Geometry

`inner_width` is the card width the layer geometry is authored for. The official
client falls back to `FRAME_DEFAULT_INNER_WIDTH` (1200) when the catalog omits
it or sends zero; a value above `MAX_FRAME_INNER_WIDTH` (8192) is treated the
same way. Each overflow is clamped to `inner_width`, so a decoration can never
claim to reach further than the card it decorates.

`ProfileFrame.overflow(forWidth:)` scales the three overflow values to a real
card width:

```
scale = width / innerWidth
top, bottom, side = overflowTop * scale, overflowBottom * scale, overflowHorizontal * scale
```

A `label` longer than `MAX_FRAME_LABEL` (256 bytes) or containing a control
character is dropped to an empty string rather than shown.

## What is not drawn

**The frame is read, cached and exposed, but nothing paints it.** The layer
artwork is named by the layer `id`, and the catalog response carries no address
for it. The address is therefore unknown, and inventing one would produce
requests that either 404 or, worse, silently resolve to the wrong asset. Until
the address is confirmed, `ProfileFrame` is data only.

Consequently:

- the profile card does not reserve the frame's overflow, so its layout is
  unchanged;
- `ProfileFrameBackdrop` does not exist;
- the `label` is not shown anywhere.

## Caching

`AppModel.loadProfileFrame(_:)` caches per SKU, including the `nil` answer, so a
user with no frame costs one request. A failed lookup is not cached, so a
transient error does not pin the card to "no frame" for the session. The cache
is cleared with the rest of the session state on sign-out.

## Tests

Rust: `pc-http` covers the catalog decode, the layer filtering, the width
fallback, the label rejection, the overflow clamp and the `403`/`404` path;
`pc-ffi` covers the projection and the profile's frame SKU.

Swift: `ProfileFrameTests` covers the view-to-model projection, the front/back
split, dropping a layer with no id, dropping a frame with no surviving layer,
the overflow scaling including a zero width, and the cache including the
uncached failure.

The UI was never visually verified — screen capture is unavailable in this
environment — and there is no frame rendering to verify in any case.
