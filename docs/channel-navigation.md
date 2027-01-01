# Swift channel navigation (B7)

`CoreDiscordClient.projectedChannels(guild:)` reads only
`projectedGuildChannels(guild:)`; it does not clone the account projection.
The service protocol defaults to no local listing so existing mocks and services
continue to use their existing `channels(guild:)` implementation.

On a guild's first selection, a received, usable local listing replaces the
previous unconditional guild-channel REST request. A received empty array is a
usable empty sidebar, distinct from missing or unreceived data. Missing names on
recognized channel types make the listing insufficient and preserve user-driven
REST fallback. Unknown channel types are omitted rather than converted to text.
Projected thread types 10/11/12 use the existing thread navigation storage and
never become ordinary sidebar entries. Categories, parents, positions, topics
and NSFW flags are mapped where supported by the existing Swift model.

`is_private` on a projected channel means `@everyone` cannot view it, or for a voice or stage channel cannot
connect; the sidebar then draws a lock on its icon. It stays false when the server's roles or the channel's
overwrites are not known.

Search resolves named `in:` filters locally when every requested name uniquely
matches a usable received listing (including known threads). Missing or ambiguous
names fall back to the existing REST guild-channel request, since a gateway list
can be partial. Numeric `in:` filters need no channel-list request. Retry explicitly
requests REST even when local data was received. Ordinary revisits retain the
existing per-guild sidebar cache.

Scoped `channelsChanged` invalidations reread only that guild locally. They do
not fetch REST. A previously projected selected ID disappearing clears selection,
member selection and activation; an absent projected guild also clears it. An ID
never seen in the projection is not declared deleted merely because it is absent
from a partial listing. Reset invalidates pending reads and sidebar/thread state,
rereads the selected guild locally and preserves a selection absent from the
new partial projection; an absent guild still clears it. Selection generations prevent late reads from changing newer user
navigation. Existing timeline reset/resync behavior remains in place.

These are provenance and navigation policies, not permission checks. A supplied
array may be partial; unknown kinds, inaccessible channels, thread membership,
archived thread coverage and effective visibility are not resolved here. REST
fallback cannot discover all threads. No eager background REST reconciliation,
prefetch, new gateway settings or persistence is introduced. Validation uses only
synthetic offline fixtures and isolated Swift build outputs.

Lists are ordered by `Channel.listedBefore`: voice and stage channels after the others, then position, then id.
Text and voice channels are numbered separately, so equal positions are normal, and the REST and gateway lists
arrive in different orders. A channel is dragged or stepped only among its own kind.

