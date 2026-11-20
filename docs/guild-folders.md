# Server folders

The guild rail's layout — which servers sit in which folder, in what order, with what
name and colour — is not a gateway object. Discord stores it inside the account settings
blob at `GET|PATCH /users/@me/settings-proto/1`, a base64 protobuf that also carries the
status, the guild positions and every other account preference.

Reading was already in place: `pc-account` decodes the blob on READY and on
`USER_SETTINGS_UPDATE` and projects `guild_folders` into the account snapshot. This slice
adds the write path and the rail UI.

## Why the write path is not a rebuild

A save must never re-encode the whole blob. `pc-account`'s prost types model only tags 11
and 14, so re-encoding them would drop the status and everything else the client does not
model. `pc-http::guild_folders` therefore keeps the bytes it read:

- the folder subtree's non-entry fields (tag 2, the guild positions) are carried verbatim;
- each entry's unknown fields are carried verbatim, keyed by the entry they belong to;
- only tag 14's repeated tag-1 entries are replaced.

The patch is `{ "settings": <base64 of field 14 only>, "required_data_version": <version> }`.

`required_data_version` is Discord's data version for the **entire** settings blob, so it
moves for unrelated settings and cannot detect a concurrent folder edit on its own. The
save therefore re-reads the blob first and refuses when the folders differ from the base
the caller edited (`Error::FolderSettingsChanged`). It then decodes the response and
refuses again when the confirmed folders differ from what was sent, so a silent no-op is
reported rather than assumed to have worked.

## Wire shape

`Settings` (top level):

| tag | field | use |
|---|---|---|
| 1 | `Version` message | sub-field 3 is the data version |
| 14 | `GuildFolders` message | the folder subtree |

`GuildFolders`:

| tag | field | use |
|---|---|---|
| 1 | repeated `GuildFolder` | one rail entry |
| 2 | repeated `fixed64` | guild positions, kept verbatim |

`GuildFolder`:

| tag | field | use |
|---|---|---|
| 1 | repeated `fixed64` | guild ids, packed |
| 2 | `Int64Value` | folder id; absent means a standalone server |
| 3 | `StringValue` | folder name |
| 4 | `UInt64Value` | colour, `0xRRGGBB` |

The packed guild ids are read as little-endian `fixed64` chunks, which is what
`pc-account`'s existing decoder already assumes. A payload whose length is not a multiple
of eight is rejected rather than guessed at.

## Limits

`MAX_FOLDERS` 1000, `MAX_GUILDS` 1000, `MAX_NAME_CHARS` 100, `MAX_NAME_BYTES` 400,
`MAX_SETTINGS_RESPONSE` 6 MiB (Discord accepts a 5 MiB base64 value; the rest is the JSON
envelope), `MAX_FOLDER_WIRE` 128 KiB for the subtree.

A layout is valid when every folder id is non-zero and distinct, every guild id is
non-zero and appears once across the whole layout, an id-less entry holds exactly one
guild, the colour is inside `0xRRGGBB` and the name has no control characters.

## Normalization

Other clients leave layouts Discord's own client still draws, so a read normalizes instead
of rejecting:

- each server keeps its first placement;
- an id-less entry holding several servers splits into standalone entries;
- an empty id-less entry disappears;
- a zero or repeated folder id gets a fresh one.

## Swift surface

`GuildFolderLayout` is the editable value: `folders` in rail order plus `version`. Every
edit is a pure mutating method on it — `move(guild:into:)`, `remove(guild:)`,
`createFolder(name:guilds:color:)`, `rename(folder:to:)`, `recolor(folder:to:)`,
`dissolve(folder:)`, `moveEntry(key:to:)` — so the invariants are testable without a
service. `AppModel` applies an edit optimistically, saves, and restores the previous
layout when the save is refused.

The rail reads the layout once per session (`AppModel.loadGuildFolders`), because it lives
in the settings blob rather than in the gateway payload. A guild the layout does not place
keeps its place at the end, so a stale layout can never hide a server.

## Not verified

- Nothing here was exercised against a live Discord account. The routes, the protobuf
  round trip and the refusal paths are covered by offline fixtures only.
- The UI was never visually verified: screen capture is unavailable in this environment.
  The context menus, the colour swatches and the editor sheet compile and their state
  transitions are tested, but their layout is unconfirmed.
- The guild positions (tag 2) are preserved verbatim and never recomputed, so whether a
  reorder takes effect depends on Discord honouring the entry order. A rename or a colour
  change is unaffected by this.
- Drag-to-reorder is wired through a `DropDelegate` on each rail row, but the gesture was
  never performed: the drop path is covered only by `moveEntry` and the model test.
