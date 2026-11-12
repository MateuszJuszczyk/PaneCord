# Message context through FFI

`PaneClient.channel_messages_around(channel, around, limit)` fetches one authenticated page and returns `MessageView` records in ascending snowflake order. The limit is clamped to 1–100; the page may contain fewer results, need not contain the target, and is not guaranteed to be centered. Errors and cancellation follow `channel_messages`.

The request uses the same bounded snapshot ticket and projection as history. Gateway mutations after the ticket take precedence for retained messages, and tombstones prevent deleted rows from returning within the cache's bounded guarantees. A reset, eviction, or close invalidates an outstanding ticket; no channel is opened or subscribed implicitly. The cache does not guarantee preservation of partial updates to uncached rows.

This is a bridge primitive only; consuming it for search or pins navigation, scrolling, and highlighting remains separate work. Synthetic tests do not establish live account behavior. Generated bindings must be regenerated after concurrent work finishes.
