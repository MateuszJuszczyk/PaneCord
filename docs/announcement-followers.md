# Announcement channel followers

An announcement channel publishes into other channels through a webhook per
follower. PaneCord can follow a channel into another, list who follows it, and
undo a follow. Nothing here is verified against a live account.

## Routes

| Purpose | Route |
|---|---|
| Follow into a channel | `POST /channels/{channel}/followers` with `{"webhook_channel_id": "…"}` |
| List followers | `GET /channels/{channel}/followers` |
| Undo a follow | `DELETE /channels/{channel}/followers/{webhook_id}` |

`{channel}` is always the announcement channel being followed, never the target.

The follow response is a `FollowedChannel` (`channel_id`, `webhook_id`). The list
response is an array of the follower **webhooks**, so each entry's `id` is the
webhook that undoes the follow and its `channel_id` is the channel the
announcement is republished into:

```json
[
  { "id": "40", "channel_id": "11", "guild_id": "5", "name": "news" },
  { "id": "41" }
]
```

A follower that omits `channel_id`, `guild_id` or `name` is still a follower: the
webhook id alone is enough to undo it, so it is kept rather than dropped. The
core reports an omitted id as `0` and the app model turns `0` back into `nil`, so
a missing target is never mistaken for channel zero.

## Validation

`channel_followers` and `unfollow_channel` both reject a zero id with
`Error::InvalidId` before touching the transport. `follow_announcement_channel`
additionally rejects following a channel into itself with
`Error::InvalidChannelSettings`.

## App model

- `loadChannelFollowers(_:)` fills `channelFollowers[channel]`. A failure sets
  `channelFollowersError` and **keeps the previous list**, so a transient error
  does not read as "nobody follows this". A second call while one is in flight is
  ignored, so the sheet cannot ask twice.
- `unfollowChannel(_:webhook:)` removes the row only after the server accepts. A
  refused unfollow leaves the list truthful and reports the error. The webhook is
  tracked in `unfollowingWebhooks` while in flight, so a row cannot be removed
  twice.
- Both are cleared with the rest of the session state on sign-out.

## UI

`FollowAnnouncementView` is the sheet behind the announcement channel's follow
action. It keeps the target picker and adds a "Followed by" section listing each
follower with a Remove control. A follower is labelled with its channel name when
the guild still knows the channel, otherwise its webhook name, and finally its
raw id, so a row is never blank.

The sheet is fully localized (`announcement.follow.*`, `announcement.followers.*`)
in English, Polish and German.

## Tests

Rust: `pc-http` covers the list projection including a follower with no target
channel, the exact `GET` and `DELETE` routes with no body, and the zero-id
rejection that never reaches the transport. `pc-ffi` covers the projection into
`ChannelFollowerView` and the same rejections.

Swift: `ChannelFollowerTests` covers the projection, the `0`-to-`nil` mapping, a
zero channel loading nothing, the list filling from the service, an unfollow
removing only its own row, a refused unfollow keeping the row, a zero-id unfollow
making no request, and a follow appearing in the list.

The UI was never visually verified — screen capture is unavailable in this
environment — so the sheet's layout and the follower rows are unconfirmed.
