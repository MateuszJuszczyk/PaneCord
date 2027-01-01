# Local cosmetics

A person can draw a banner, avatar decoration, nameplate or profile effect for any user on their
own Mac. Nothing is sent to Discord and nobody else sees it: the views ask `LocalCosmeticsStore`
before they draw what the account projection reports, and the projection itself is never changed.

**Status: implemented, offline-tested and checked in mock mode, not verified against a live
account.** In particular, the Shop catalog's artwork fields come from unofficial documentation.

## Storage

`~/Library/Application Support/PaneCord/local-cosmetics.json`, keyed by user ID, next to a
`LocalCosmetics/` folder with imported images:

```json
{
  "version": 1,
  "users": {
    "123456789012345678": {
      "banner": { "file": "banner-01.png" },
      "avatarDecoration": { "url": "https://cdn.discordapp.com/avatar-decoration-presets/a_1f.png" },
      "nameplate": { "file": "plate.png", "animatedFile": "plate.gif", "palette": "sky" },
      "profileEffect": { "layers": [{ "file": "back.png", "z": 0 }] }
    }
  }
}
```

Every cosmetic is optional. A picture is a `file` in `LocalCosmetics/` or a Discord `url`; the
file wins while it exists. `profileEffect` takes `layers`, or the `sku` of a catalog effect. The
other fields (`animated`, `animatedUrl`, `asset`, `sku`, `label`, `palette`) have defaults.

The file is meant to be edited by hand too, so the store is careful with it:

- Every change reads the file first and keeps what was edited there meanwhile.
- A file that does not parse, or has a key nobody knows, is reported with its place, such as
  `(users.5.nameplate.pallete)`, and is not written until it is fixed.
- An entry whose key is not a user ID draws nothing and is written back unchanged.
- An imported image is deleted when the change that stops using it is saved. The folder is never
  swept, and files the person put there are left alone.

## Where it is drawn

| Cosmetic | Point | Notes |
|---|---|---|
| Avatar decoration | `User.shownDecoration` | every `AvatarView` |
| Nameplate | `User.shownNameplate` | member rows and the profile card |
| Banner, profile effect | `UserProfileView` | also before the profile has loaded |

A local cosmetic is drawn even when Settings hides other people's own. An imported effect image
plays as one loop; a catalog effect is a still backdrop, as in [profile effects](profile-effects.md).
Reduce Motion and the GIF autoplay setting apply to both.

## Image sources

Links must pass `MediaPipeline.allowed` and point to a Discord host. Imported images are PNG, APNG,
JPEG, GIF or WebP up to 20 MB, checked to be images and copied under a fresh name.

`panecord-local-cosmetic://<name>` is how the pipeline reads them. The name is ASCII letters, digits,
`.`, `-` and `_` with an image extension, so it cannot name another folder, and only a regular file
directly inside `LocalCosmetics/` is opened. These images need no signed-in account, make no request
and are not copied to the disk cache.

## Settings

Settings → Appearance → Local cosmetics lists the overrides. The editor shows a live preview on a
profile card and a member row, and fills each slot from an image, a link or **Discord Catalog…**.

The catalog is the same `GET /collectibles-categories/v2` read as the Shop page, made when the picker
is first opened in an editor. It offers decorations, nameplates and effects under the same validation
as equipped ones, and each collection's own wide artwork as banners, since the Shop sells no profile
banners. Picking an item buys nothing and grants no entitlement.

The editor makes two other reads: the profile of a user PaneCord already knows, as opening their card
does, and the product of a catalog effect, once its SKU has stopped changing for 400 ms.

## Tests

`LocalCosmeticsTests` covers storage, hand edits, broken files, image cleanup, path escapes, link
policy, drawing precedence, the editor's draft and the catalog. `catalog.rs` covers the artwork a
product carries, and `NameplateTests` that a backdrop stays inside its row.

## Not covered

- Name styles and profile frames have no local override.
- Server-specific profiles are not separate: an override applies to a user everywhere.
- Animation inside a catalog effect's layers is not played.
