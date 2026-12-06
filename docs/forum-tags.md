# Forum tags

Forum tags were read-only: `forum_details` returned `available_tags`, and a post could be
tagged and retagged. There was no way to create a tag, rename it, reorder it, delete it
or mark it as moderator-only.

This batch adds writing the whole tag set.

## Core (`pc-http`)

```rust
pub struct ForumTag {
    pub id: pc_model::Snowflake,
    pub name: String,
    pub moderated: bool,
    pub emoji_id: Option<pc_model::Snowflake>,
    pub emoji_name: Option<String>,
}

/// One tag as the client sends it. `id` is absent for a tag Discord has not created yet.
pub struct ForumTagInput {
    pub id: Option<u64>,
    pub name: String,
    pub moderated: bool,
    pub emoji_id: Option<u64>,
    pub emoji_name: Option<String>,
}

pub const MAX_FORUM_TAGS: usize = 20;
pub const MAX_FORUM_TAG_NAME: usize = 20;
pub const MAX_FORUM_TAG_EMOJI_NAME: usize = 32;

pub async fn set_forum_tags(
    &self,
    channel: u64,
    tags: &[ForumTagInput],
) -> Result<Vec<ForumTag>, ThreadActionError>
```

Discord has no route for a single tag, so renaming, reordering, adding and removing are
all one `PATCH /channels/{channel}` carrying the full `available_tags`. A tag without an
`id` is new and gets an identifier in the response; a tag left out of the request
disappears.

Validation before transport:

| Input | Result |
|---|---|
| `channel == 0` | `InvalidInput` |
| more than 20 tags | `InvalidInput` |
| name empty after trimming | `InvalidInput` |
| name longer than 20 characters | `InvalidInput` |
| `id == Some(0)` | `InvalidInput` |
| two names identical after trimming | `InvalidInput` |
| the same `id` twice | `InvalidInput` |
| `emoji_id` and `emoji_name` together | `InvalidInput` |
| `emoji_id == Some(0)` | `InvalidInput` |
| `emoji_name` empty after trimming | `InvalidInput` |
| `emoji_name` longer than 32 characters | `InvalidInput` |

Names are trimmed before comparison and before sending, so `" Help "` and `"Help"` collide,
and `"Help"` is what goes to Discord.

## Bridge (`pc-ffi`)

```rust
pub struct ForumTagView {
    pub id: u64, pub name: String, pub moderated: bool,
    pub emoji_id: Option<u64>, pub emoji_name: Option<String>,
}
pub struct ForumTagInput {
    pub id: Option<u64>, pub name: String, pub moderated: bool,
    pub emoji_id: Option<u64>, pub emoji_name: Option<String>,
}

pub async fn set_forum_tags(
    &self,
    guild: u64,
    channel: u64,
    tags: Vec<ForumTagInput>,
) -> Result<Vec<ForumTagView>, CoreError>
```

The bridge first reads `forum_details` to reject a channel from another guild before the
`PATCH` is sent. The response is mapped to `ForumTagView` without extra validation, because
Discord is the only author of identifiers.

## App

```swift
// ForumClientService
func setForumTags(guild: UInt64, channel: UInt64, tags: [ForumTagDraft]) async throws -> [ForumTag]

// ForumModel
func replaceTags(_ drafts: [ForumTagDraft]) async -> Bool
```

`ForumTagDraft` carries `id: UInt64?`, `name`, `moderated`, `emojiID: UInt64?` and
`emojiName: String?`. `ForumTagRules.validate` trims names and emoji, and rejects a set
that Discord would reject, returning the trimmed drafts, so what is sent is exactly what
passed validation. `CoreDiscordClient` runs the validation again before the bridge, so
both entry points are covered.

`ForumTagRules.parseEmoji(_:)` reads a row's emoji field: empty means no emoji, digits only
is `ForumTagEmoji.custom(id)`, anything else is `ForumTagEmoji.unicode(name)`. A zero
identifier and a name longer than 32 characters are rejected. `ForumTag.emoji` exposes the
same thing in a drawable form: `imageURL` for a custom emoji (CDN, `size=32`) and nil for
unicode, which is drawn as text.

`ForumModel.replaceTags` replaces `details` with the response and prunes the tag filter
(`ForumTagFilter.prune`), because the filter could point at a tag that has just gone away.

`MockDiscordClient` keeps per-channel overrides, assigns identifiers to new tags and
rejects an `id` the channel does not know.

## UI

`ForumTagManagementSheet` opens from the **Tags…** button in the forum header, visible
only with `MANAGE_CHANNELS` in the guild. The list of rows has an **Emoji** field (56
points), a name field, a **Staff only** checkbox and a trash button; **Add tag** appends a
row, and the counter shows `n of 20`. There is a single save: the whole set goes in one
request, and the sheet closes only after the service confirms.

`ForumTagChip` draws the emoji and the name together and is used in three places: the
filter above the post list, the tag picker when creating a post, and the retagging sheet.
The emoji is decorative, so the accessibility label is just the tag name, and a custom
emoji that has not loaded yet leaves an empty space instead of a placeholder, so the chip
does not jump.

The permission is read from the guild's role bitfield, not from channel overrides, for the
same reason as `moderationPermissions`: the app does not cache overrides.

## What is missing

- **Nothing was checked on a live account.** The route, the projection and the error
  mapping are exercised only against a transport stub and the mock.
- **The UI is not verified visually.** Screenshots are blocked in this environment, so the
  sheet layout, the field widths and the checkbox are unconfirmed beyond compilation.
- **Emoji are typed as text.** A row has an **Emoji** field: digits only is the identifier
  of a custom emoji, anything else is a unicode emoji. There is no picker over the
  server's emoji or the system palette, so a custom emoji has to be pasted as an identifier.
- **No drag reordering.** Order is the order
  of the rows in the list, so moving a tag required deleting it and adding it at the end,
  which changes its identifier and breaks the assignments on existing posts.
- **No channel-level permission.** A member who got `MANAGE_CHANNELS` only through a
  channel override will not see the button.
- **A save overwrites the whole set.** Two people editing tags at the same time overwrite
  each other; the last save wins, because Discord does not version this resource.

## Reordering (2026-11-18)

Discord has no per-tag route, so the order of the `available_tags` array the client sends
is the order the tags appear in. `ForumTagOrder` holds the pure part:

```swift
public enum ForumTagOrder {
    public static func move<T>(_ items: [T], from: Int, to: Int) -> [T]
    public static func move<T: Identifiable>(_ items: [T], id: T.ID, to: Int) -> [T]
    public static func canMove(_ index: Int, in count: Int, up: Bool) -> Bool
}
```

`move` clamps nothing and traps nothing: an index outside the list, or a move onto itself,
returns the list unchanged, so a stale row cannot crash the sheet. `canMove` reports
whether a row has a neighbour in that direction, which is what disables the first row's up
button and the last row's down button.

The id overload exists for drag. A drag carries the row's `UUID`, not its index, so a row
deleted or reordered while the pointer is down cannot move the wrong element: an unknown id
returns the list unchanged. It resolves the id to an index and delegates to the index
overload, so both paths share one definition of "move".

Each row carries a grip on the left and the two-button chevron column beside it. The grip
is `.onDrag` and the row is the `.onDrop` target, so the same reorder is reachable by
pointer and by keyboard. The move is applied on drop rather than on hover, so the list does
not shuffle under the pointer. A reorder is saved with the rest of the set, since every
edit is one `PATCH`.

Neither the grip nor the chevron column has been checked visually, and the drag gesture has
not been exercised: the tests cover `ForumTagOrder` only, not the SwiftUI drop path.
