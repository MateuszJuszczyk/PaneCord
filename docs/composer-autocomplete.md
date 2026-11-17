# Composer autocomplete

Updated 2026-11-17. Typing `@` or `#` in the composer now offers members and channels.
Implemented and covered by offline tests; nothing here was exercised against a live
account in this batch.

## Detection

`ComposerAutocomplete.token(in:caret:)` scans back from the caret to the start of the
current word and accepts the word only when it opens with `@` or `#`. Consequences:

- `mail@example` and `a#b` never trigger, because the sigil does not open the word.
- The caret decides, not the end of the buffer, so editing mid-sentence works.
- Whitespace (`space`, `tab`, `LF`, `CR`) ends a word; a second sigil (`@a@b`) means the
  user started a new token, so the old one stops matching.
- Queries longer than 32 UTF-16 units are ordinary text, not a query.

Offsets are UTF-16 so the composer can replace the token without re-deriving indices.

## Ranking

Prefix matches rank before substring matches; inside each group the caller's order is
kept, so members stay in role order and channels in position order. Matching is
case-insensitive and covers both the member's display name and `@username`. Results are
capped at 8.

Channels exclude categories and include voice channels and loaded threads (a thread
shows a `Thread` subtitle). Members come from `AppModel.currentMembers`, which is the
selected guild's directory or the DM's recipients.

## Insertion

`ComposerInput.replace(_:with:...)` replaces an explicit UTF-16 range and places the
caret after the replacement. It refuses a range outside the buffer and a result past the
2 000-character limit, so autocomplete cannot create an unsendable draft. `insert` now
delegates to it using the stored selection.

Accepted suggestions insert `<@id>` or `<#id>` plus a trailing space, so the next
keystroke lands outside the token.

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

- No role autocomplete (`@&`): the app has no guild-wide role list, only the roles
  attached to loaded members.
- No `:emoji:` autocomplete; the emoji picker covers insertion.
- No code-block or spoiler awareness: a token inside `` ` `` still offers suggestions.
- No member search beyond the loaded directory, so a guild whose member sync is partial
  offers only the members it has.
- The suggestion list is not visually verified in this batch; only the offline tests ran.
