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
| `snapshots` | opaque `account` READY JSON and `navigation` JSON | 8 MiB per value |
| `channels` | recently written channel IDs and timestamps | 16 channels |
| `messages` | one JSON `pc_model::Message` per row | 1 500/channel, 64 KiB/message |

Writes are best effort. Oversized snapshots/messages are skipped. Channel
pruning keeps the 16 most recently written channels and their messages.

## Cold start

`PaneClient::new` restores the cached `account` and `navigation` snapshots before
any network work. `PaneClient::start(token)` compares a SHA-256 hash of the token
with the cached hash; a mismatch clears the cache and resets the in-memory
projection, so one account never sees another account's data.

The Swift `AppSession` installs the model immediately when
`navigationSnapshot().userId` is present, showing cached guilds, channels, DMs,
members and read state. The gateway continues connecting in the background; a
READY resets and refreshes the projection. `channel_messages` falls back to the
cached newest page only when the transport fails, so permission and HTTP errors
are not hidden.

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
