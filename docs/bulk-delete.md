# Bulk message delete

Deleting one message has its own route. Deleting several at once uses Discord's bulk
route, which takes 2 to 100 ids in a single request and refuses messages older than two
weeks.

## Route

| Call | Route | Notes |
|---|---|---|
| `bulk_delete_messages` | `POST /channels/{channel}/messages/bulk-delete` | Body `{messages: ["id", …]}`. Requires `MANAGE_MESSAGES`. |

The response is `204 No Content`, so the bridge reports how many ids it sent rather than a
count the server confirmed.

## Validation

`pc-http::bulk_delete_messages` rejects, before any transport call:

- a zero channel (`Error::InvalidId`);
- fewer than two or more than `MAX_BULK_DELETE` (100) ids;
- a zero id;
- a duplicate id.

All four map to `Error::InvalidBulkDelete`, which the bridge reports as
`CoreError::InvalidState`. The two-week age limit is the server's; the client does not
check message timestamps, because the ids it holds may be older than the local clock
suggests.

## App surface

`ChannelTimeline.bulkDelete(ids:)` is the only entry point. It:

- drops local failed sends without a request, since the server never saw them;
- falls back to the per-message route when exactly one sent message is selected, because
  the bulk route needs two;
- refuses more than 100 sent messages with a localized error rather than splitting the
  request;
- removes every deleted message from the timeline on success and leaves them in place on
  failure, setting `lastError`.

The sheet is `BulkDeleteView`, opened from **Delete Messages…** in a channel's context
menu. It lists the newest 100 loaded sent messages with checkboxes, offers **Select All**
and **Clear**, shows the selection count, and deletes behind a confirmation that names the
count. Discord's own client selects inline in the message list; this sheet is a separate
surface because the message list has no multi-select mode.

## Not covered

- Nothing was verified against a live account; the route is exercised against fake
  transports and the mock client only.
- The sheet was never seen on screen, because screen capture is unavailable in this
  environment.
- Only messages already loaded in the timeline can be selected, so a channel that was
  never opened shows the empty state.
- The sheet does not filter by author, so deleting "everything from this user" means
  ticking the rows by hand.
- No `MANAGE_MESSAGES` check is made locally; the button is offered in every messageable
  channel and the server decides.
