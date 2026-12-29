# Offline cache

Updated 2026-11-17. The Rust core owns a bounded SQLite cache so a validated
session can render the last account, navigation and recent messages without a
network round trip. The cache never stores credentials.

## Storage

`pc-cache` opens `panecord-cache-v1.sqlite3` in `ClientConfig.cache_dir` with
WAL and `synchronous=NORMAL`. The schema is versioned with `PRAGMA user_version`;
an unknown or older version drops the disposable tables and recreates them.

| Table | Contents | Bound |
|---|---|---|
| `meta` | account token hash (SHA-256, never the token) | 1 row |
| `snapshots` | opaque `account` READY JSON and `navigation` JSON | 32 MiB per value |
| `channels` | recently written channel IDs and timestamps | 16 channels |
| `messages` | one JSON `pc_model::Message` per row | 1 500/channel, 64 KiB/message |

Writes are best effort. Oversized snapshots/messages are skipped. Channel
pruning keeps the 16 most recently written channels and their messages.

All writes go through one `panecord-cache` thread (`pc-ffi::disk`) in submission
order, so the gateway loop and history requests never wait on SQLite or on READY
serialization. A page of messages is one transaction; the per-channel bound is
enforced once per write and the channel bound only when more than 16 channels are
recorded. The queue holds 256 writes; a full queue drops the write. Sign-out clears
the cache through the same queue, after every earlier write.

## Cold start

`PaneClient::new` restores the cached `account` and `navigation` snapshots before
any network work. `PaneClient::start(token)` compares a SHA-256 hash of the token
with the cached hash; a mismatch clears the cache and resets the in-memory
projection, so one account never sees another account's data.

The Swift `AppSession` creates and starts the client off the main thread and
installs the model immediately when `hasCachedStartup()` is true, showing cached
guilds, channels, DMs, members and read state. The gateway continues connecting in
the background; a READY resets and refreshes the projection.

Opening a channel is cache first: `ChannelTimeline.loadInitial` shows
`cached_channel_messages` (disk only, no request) at once, then replaces it with the
live newest page. Cached rows the gateway has not changed meanwhile give way to the
live page, so a message deleted while away does not survive. A list at the newest message stays
there; a reader who already scrolled up keeps their place as long as the live page
shares a message with the cached one, and otherwise lands on the newest message. `channel_messages`
still falls back to the cached newest page only when the transport fails, so
permission and HTTP errors are not hidden.

On explicit sign-out the cache is cleared (`shutdown(logout: true)`). A crash or
sign-out failure can leave bytes on disk; the cache is not encrypted.

## Tests

- `pc-cache`: snapshot roundtrip and size rejection, per-channel and channel-count
  bounds, clear, unknown-schema recreation.
- `pc-ffi`: cold start from cached account/navigation/messages with a failing
  transport, and a real READY writing both snapshots for the next process.
- `pc-store`/`pc-account`: navigation/account restore paths used by the cache.

All tests are offline. Live-account startup, cache corruption and disk-full
behavior remain unverified.
