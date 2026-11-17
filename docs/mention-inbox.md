# Mention inbox

The toolbar inbox lists the newest messages that mention the account, across every
channel the session has seen. It is a local projection: the Rust core already decides
which messages are mention candidates, and this panel only keeps the newest ones and
their read state.

## What counts as a mention

`pc-ffi::notification_event` produces a candidate for every `MESSAGE_CREATE` that is not
the account's own message. `mentions_me` is true when `mention_everyone` is set or the
`mentions` array contains the account. `MentionInboxStore.record` keeps a row only when
`mentionsMe` is true and the message is not a DM.

DMs are excluded on purpose: the sidebar already carries their unread state, and
duplicating every DM message would bury the mentions that need attention.

## Ordering, bounds and dedupe

- Rows are ordered by message ID descending. A snowflake orders chronologically, so the
  newest mention is always first regardless of arrival order.
- The list is capped at `MentionInboxStore.limit` (100). The oldest row is dropped.
- A message ID is recorded once. A duplicate event, or a backfill of a message already
  present, is ignored.
- The preview collapses whitespace and is truncated to 140 characters. The core already
  strips Markdown before the event reaches Swift.

## Read state

- A live mention arrives unread and counts toward the toolbar badge.
- Opening a channel marks that channel's rows read (`markRead(channel:)`), which is
  called from `AppModel.selectChannel`.
- `markAllRead()` clears the badge without removing rows.
- `dismiss(_:)` removes one row; `clear()` empties the list.

## History backfill

`AppModel.selectChannel` calls `backfill(_:channel:guild:)` with the loaded timeline, so
mentions that arrived before the session started still appear. Backfilled rows are
inserted as **read**: history must never inflate the unread badge.

## Persistence

Rows are stored as JSON under `PaneCordMentionInboxV1` in `UserDefaults`, bounded to the
same 100 entries. `AppModel` passes `nil` when `persistsAppearance` is false, which is how
tests avoid touching the real defaults. Sign-out clears the stored list through
`clearLocalInbox()`.

## UI

`MentionInboxView` is a toolbar popover. Each row shows the author avatar, the author
name, the channel name, the preview and a relative timestamp derived from the snowflake.
Clicking a row opens the channel and jumps to the message; the context menu offers Open
and Dismiss. The toolbar button carries a `MentionBadge` with the unread count.

## Known gaps

- No server-side inbox. Discord's `/users/@me/mentions` endpoint is deprecated and is not
  used, so the list only covers what this session received plus what the loaded timelines
  contain.
- No per-guild or per-channel filtering, no "unreads" tab, and no role-mention rows.
- The inbox is not visually verified: screen capture is blocked in this environment.
