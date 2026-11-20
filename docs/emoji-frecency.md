# Frequently used emoji

The account's two emoji rankings, read from and written to `settings-proto/2`. Discord keeps
the message ranking and the reaction ranking apart, so an emoji used as a reaction does not
climb the message ranking.

## Where it sits in the blob

`GET /users/@me/settings-proto/2` returns `{ "settings": "<base64>", "out_of_date": bool }`.
The base64 value is a protobuf message:

| Outer tag | Meaning |
|---|---|
| 1 | data version, in its own submessage at tag 3 |
| 3 | GIF favourites, carried through untouched |
| 6 | `emoji_frecency`, the message ranking |
| 13 | `emoji_reaction_frecency`, the reaction ranking |

Each ranking is a repeated map entry at tag 1:

| Tag | Meaning |
|---|---|
| 1 | the key: a custom emoji id, or a unicode emoji's Discord name |
| 2 | the `FrecencyItem` |

Inside the item:

| Tag | Meaning |
|---|---|
| 1 | total uses |
| 2 | recent use times, repeated `uint64` milliseconds, packed or not |
| 4 | the stored score, an `int32` |

`out_of_date: true` means the blob is stale and is refused rather than read.

## Reading

`pc_http::emoji_frecency::EmojiFrecency` carries the two ranked key lists and the data
version. Keys are ranked by the stored score, then by total uses, then by the key itself, so
the order is stable across reads. A malformed entry is skipped rather than failing the read,
and a blob with no ranking reads as two empty lists. A key longer than `MAX_EMOJI_KEY` (64
bytes) or carrying a control character is not ranked.

A blob with no data version, a duplicate version or ranking subtree, an unparseable base64
value, or a missing `settings` key is refused with `UnsupportedEmojiFrecency`.

## Writing

A save never rebuilds the blob. It re-reads it, rewrites only the entry for the key being
recorded, and carries every other entry and field through as raw bytes — the other ranking,
the GIF favourites, and anything this client does not model. The request body is

```json
{ "settings": "<base64>", "required_data_version": <version> }
```

The new use increments the total, appends the timestamp, keeps only the newest
`MAX_RECENT_USES` (10) times, and recomputes the score. The weights are this client's own —
100 for a use in the last three days, then 70, 50, 30, 10, and 0 beyond eighty days — so the
order is plausible rather than identical to Discord's.

An entry this client cannot fully read is kept rather than replaced, and a save that would
push the ranking past `MAX_ENTRIES` (500) is refused with `InvalidEmojiFrecency` before the
transport. The response is decoded and checked: a save whose key is not in the returned
ranking is reported with `EmojiFrecencyChanged` rather than assumed to have landed.

## FFI

`EmojiFrecencyView` is a `uniffi::Record` with `messages: Vec<String>`,
`reactions: Vec<String>` and `version: u64`. `PaneClient` exposes `emoji_frecency()` and
`record_emoji_use(key, reaction)`. The timestamp comes from the system clock inside the FFI
wrapper, so the core stays deterministic and the tests pass their own.

## App

`EmojiFrecency` mirrors the record and carries `displayKeys`, which puts the message ranking
first, drops repeats, and caps the list at `displayLimit` (24).

`EmojiPickerView` gained a **Frequently used** category between the server emoji and the
unicode categories. It is only drawn when there is something to show, so an account with no
ranking sees the strip it had before. A key is resolved to a cell by trying it as a custom
emoji id first and then as a unicode shortcode; a key this build cannot draw is skipped
rather than shown blank. Picking an emoji records a use, and a failed save is ignored
because a ranking that did not save must not interrupt sending a message.

## Tests

| Crate / suite | Coverage |
|---|---|
| `pc-http` | both rankings ranked by score then total then key; a use rewriting only its own entry while the other ranking and the GIF field survive; a new key appended; a reaction use writing the other subtree; a save Discord ignores being reported; an unusable key refused before the transport; a blob with no version, an `out_of_date` flag, bad base64 or no `settings` key being refused; a blob with no ranking reading as empty; the score weights; only the newest uses kept; key validation |
| `pc-ffi` | the round trip through the settings blob, a reaction use landing in the reaction ranking, and an unusable key refused |
| `EmojiFrecencyTests` | the seeded read, a use moving the key to the front, a reaction use, a key never appearing in both rankings, a failed read and a failed save leaving the ranking alone, the display list order and bound, and a shortcode resolving to a catalogue entry |
| `ReactionLifecycleTests` | adding a reaction recording a use while removing one does not, a custom emoji keyed by its id, and a glyph outside the catalogue recording nothing |

## Not verified

- Nothing ran against a live Discord account. The route, the wire shape and the score are
  exercised only against fake transports and the mock client.
- The category was never seen on screen: screen capture is unavailable in this environment,
  so the strip button, the grid and the empty state are unconfirmed.
- The score weights are this client's own. Discord's are not documented, so a ranking built
  here and one built by the official client will not agree exactly.
- The picker records message uses and the message row records reaction uses. A reaction
  carries the glyph rather than the shortcode, so recording one maps the glyph back through
  the catalogue; a glyph this build does not carry is not recorded, because the key would
  name nothing the picker can draw. Removing a reaction is not a use.
- The picker's other strings are still raw English literals; only the three this feature
  added go through the catalog.
