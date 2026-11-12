# Guild channel projection foundation (B7)

`pc-account` now retains guild channels separately from `private_channels`.
`AccountState::guild_channels(guild_id: &str) -> Option<Vec<GuildChannel>>`
reads and clones only the requested guild's channels under the account read lock.
`AccountSnapshot` offers the same method and a keyed `guild_channels` map.
Existing account and private-channel APIs remain available.

`None` means the guild is not in the current guild list. `Some([])` means no
channels are known for that current guild; it does **not** establish that the
server has no channels or that a complete listing has loaded. Results sort by
ascending supplied position, missing positions last, then numeric snowflake ID
(with textual fallback for synthetic/non-numeric IDs). This is a flat stable
ordering, not a sidebar category traversal. `parent_id` retains category/thread
relationships without inventing parents or positions.

Inputs are synthetic-compatible READY guild entries with either top-level guild
properties or a `properties` wrapper, nested `channels` and optional `threads`.
READY atomically replaces the projection along with the rest of the account.
GUILD_CREATE/GUILD_UPDATE merge supplied channel/thread entries; omitted entries
are not interpreted as deletion or a complete replacement. CHANNEL_CREATE and
CHANNEL_UPDATE merge into a current guild, using `guild_id` or the known channel's
guild for sparse updates. Unknown guilds are ignored until they become current.
CHANNEL_DELETE removes the matching ID. Permanent GUILD_DELETE removes the guild
and its channel map; `unavailable: true` preserves both for temporary outages.
Private channel types 1 and 3 remain on the existing private-channel path and are
not inserted into guild maps.

GuildChannel exposes identity, raw type (including future numeric values), name,
position, parent, topic, NSFW, last message ID, flags, owner ID, and typed thread
metadata (archive state/duration/timestamps, locked and invitable). Missing fields
preserve known values, explicit null clears nullable metadata, and malformed
non-null field types are ignored. Nested thread metadata also merges sparsely.
No permissions or visibility are inferred. Permission overwrites, effective
permissions, forum tags, thread membership/counts, THREAD_* event synchronization,
and list completeness tracking are outside this foundation.

This change does not add FFI records, change notifications, selection handling,
or Swift consumers. REST channel fetching remains in place until a separate
FFI/Swift integration is implemented and verified. No gateway IDENTIFY settings,
capabilities, persistence, or networking behavior changes.

Deterministic unit tests cover both READY guild shapes, ordering, category/thread
metadata, private/guild separation, sparse updates and explicit nulls, channel
create/delete, permanent/temporary guild removal, late events for removed guilds,
the current guild list, and replacement READY. Validation uses offline Cargo and
an isolated target directory; no real account data or network is required.
