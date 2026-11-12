# Swift channel visibility policy

`DiscordClientService.channelVisibilities(guild:)` returns local, three-state decisions keyed by channel ID. Its default is an empty map; missing entries and `unknown` retain existing navigation behavior. Only `denied` is filtered. The service helper applies the same rule to projected and REST fallback results and named search; a known denied local name does not cause a fallback request. No policy request uses REST.

Scoped invalidations reread policy and projection, filter cached channels and threads, and clear a denied selection. Projection `knownIDs` remain unfiltered provenance for deletion detection. Reset discards decisions and preserves a selection absent from a partial projection unless it is explicitly denied. Generation checks prevent older reads and selection cleanup from replacing newer navigation.

The core adapter now maps the narrow `guild_channel_visibilities` FFI entries by ID and preserves all three states; missing results become an empty map. Numeric search channel filters also reject known Denied decisions before HTTP. Cached fallback inventories are retained separately from display filtering so Denied → Unknown can restore known channels without a REST fetch. No live-account verification is implied.

Root regressions cover core enum mapping, denied versus unknown thread selection, restoration of a cached fallback channel after Denied → Unknown, and a held policy read across a newer selection. The tests use synthetic service actors and explicit continuations; no live account or mounted UI was exercised.
