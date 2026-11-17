# Composer autocomplete

Updated 2026-11-17. Typing `@`, `#` or `:` in the composer offers members and roles,
channels, and server emoji. Implemented and covered by offline tests; nothing here was
exercised against a live account in this batch.

## Detection

`ComposerAutocomplete.token(in:caret:)` scans back from the caret to the start of the
current word and accepts the word only when it opens with `@`, `#` or `:`. Consequences:

- `mail@example`, `a#b` and `https://` never trigger, because the sigil does not open the
  word. `12:30` is ordinary text for the same reason.
- The caret decides, not the end of the buffer, so editing mid-sentence works.
- Whitespace (`space`, `tab`, `LF`, `CR`) ends a word; a second sigil (`@a@b`, `:a:b`) means
  the user started a new token, so the old one stops matching. A closing colon therefore
  ends an emoji query.
- Queries longer than 32 UTF-16 units are ordinary text, not a query.
- An emoji query needs at least two characters, so a single colon does not open the list.

Offsets are UTF-16 so the composer can replace the token without re-deriving indices.

## Ranking

Prefix matches rank before substring matches; inside each group the caller's order is
kept, so members stay in role order, roles in position order and channels in position
order. Matching is case-insensitive and covers both the member's display name and
`@username`. Results are capped at 8.

- **Members and roles** share the `@` list. Members come from `AppModel.currentMembers`
  (the selected guild's directory or the DM's recipients); roles come from
  `AppModel.mentionableRoles`, loaded once per guild through `service.guildRoles` and
  sorted highest position first. A role shows a `Role` subtitle and its colour.
- **Channels** exclude categories and include voice channels and loaded threads (a thread
  shows a `Thread` subtitle).
- **Emoji** come from `EmojiPickerModel`, loaded only when a `:` token appears, plus the
  curated unicode shortcode table in `UnicodeEmoji`. Unavailable server emoji are dropped
  because Discord rejects sending them; animated emoji show an `Animated` subtitle. Server
  emoji rank ahead of unicode shortcodes because they are server-specific, and the unicode
  list is sorted by name inside each group so the order is stable.

## Insertion

`ComposerInput.replace(_:with:...)` replaces an explicit UTF-16 range and places the
caret after the replacement. It refuses a range outside the buffer and a result past the
2 000-character limit, so autocomplete cannot create an unsendable draft. `insert` now
delegates to it using the stored selection.

Accepted suggestions insert `<@id>`, `<@&id>`, `<#id>`, the emoji token
(`<:name:id>` / `<a:name:id>`) or the literal unicode character, plus a trailing space, so
the next keystroke lands outside the token.

## Keyboard

| Key | Behaviour while the list is visible |
|---|---|
| Up / Down | Move the highlight, wrapping at both ends |
| Tab | Accept the highlighted suggestion |
| Return | Accept instead of sending |
| Escape | Dismiss without inserting |

Return only yields to the list after the IME check, so a composing input method still
gets its native Return. Editing an existing message has no autocomplete.

The highlighted row survives a narrowing query: typing `@jo` after `@` keeps the same
candidate selected instead of jumping back to the first row.

## Known gaps

- The unicode shortcode table is curated, not Discord's full set. An unknown name produces
  no suggestion rather than a wrong glyph, and the picker still covers unicode insertion.
- `Role.isHoisted` is always false for the core projection, because the FFI role record
  does not carry hoisting.
- No code-block or spoiler awareness: a token inside `` ` `` still offers suggestions.
- No member search beyond the loaded directory, so a guild whose member sync is partial
  offers only the members it has.
- The suggestion list is not visually verified in this batch; only the offline tests ran.
