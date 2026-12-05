# Reaction user list

A reaction carried only a count and a "mine" flag. There was no way to see who is behind
it. Discord has a separate route for this, which the core did not have.

This batch adds reading the list of users who reacted.

## Core (`pc-http`)

```rust
pub async fn reaction_users(
    &self,
    channel: u64,
    message: u64,
    emoji: String,
    after: Option<u64>,
    limit: u32,
) -> Result<Vec<pc_model::User>, Error>
```

`GET /channels/{channel}/messages/{message}/reactions/{emoji}?limit={limit}` plus
`&after={after}` when a cursor is given. Discord returns the newest first, so `after`
pages deeper into the list.

Emoji encoding used to be inlined in `set_reaction`; now both routes call the shared
`encode_emoji`, because writing and reading must encode identically. Raw Unicode and
`name:id` go through the same rule.

Validation before transport: a zero channel, a zero message, an empty emoji, a `limit`
outside `1..=100` and `after == Some(0)` are `Error::InvalidId`.

## Bridge (`pc-ffi`)

```rust
pub async fn reaction_users(
    &self,
    channel: u64,
    message: u64,
    emoji: String,
    after: Option<u64>,
    limit: u32,
) -> Result<Vec<AccountUser>, CoreError>
```

The cast is `AccountUser::from`, the same shape the account projection uses:
`display_name` falls back to `username` when Discord gave no global name, and the avatar
is computed from the hash.

## App

```swift
// DiscordClientService
func reactionUsers(channel: Snowflake, message: Snowflake, reaction: Reaction,
                   after: Snowflake?, limit: Int) async throws -> [User]

// ChannelTimeline
public func reactionUsers(message id: Snowflake, reaction: Reaction,
                          after: Snowflake? = nil, limit: Int = 100) async -> [User]
```

`CoreDiscordClient` repeats the validation and builds the emoji the same way as
`setReaction`, so your own reaction and a custom reaction take the same path.
`ChannelTimeline.reactionUsers` clears `lastError` before the request and sets it after a
failure, returning an empty list, so the sheet shows a message instead of spinning forever.

`MockDiscordClient` has no per-reaction membership, so it answers with the account when the
reaction is the user's own, and with the message author otherwise. That is enough to
exercise the empty and single-row states and paging.

## UI

The reaction pill has a **Who reacted…** item in its context menu, which opens a popover
anchored to the pill: the emoji in the header, a list of names, a bot marker as an icon
with a tooltip, and a **you** marker on your own row. Clicking the pill still toggles the
reaction; the list is a separate item because toggling is far more frequent.

The popover pages. `ReactionUserPage` reads one response: a full page (100 entries) means
there may be a next one, a shorter one is the last, and the cursor is the **last** row of
the page, not the largest identifier. The **Load more** button fetches the next page from
that cursor and appends it to the list, skipping a user the list already has. Discord can
repeat a person across pages when the reaction changes while reading, and a repeated
identifier would break row identity.

## What is missing

- **Nothing was checked on a live account.** The route, the projection and the error
  mapping are exercised only against a transport stub and the mock.
- **The UI is not verified visually.** Screenshots are blocked in this environment, so the
  popover, its width and its behaviour inside a table row are unconfirmed beyond
  compilation.
- **The "you" marker comes from the local account, not from the response.** Discord does
  not say in this list who is who; the popover compares identifiers with the signed-in
  member.
- **Paging goes in one direction only.** There is no way back to the previous page or a
  jump to the end; the list grows downward.
- **The mock does not model real membership.** The mock's list is the account plus the
  author, not the set of people who actually clicked.
