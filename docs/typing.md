# Incoming typing

Discord's [Typing Start gateway event](https://docs.discord.com/developers/events/gateway-events#typing-start) identifies the channel and user, carries a Unix timestamp, and may include a guild member. It is a start pulse, not a complete list or a stop event. The client coalesces distinct IDs in each batch (at most 256), accepts only open/selected channels, and ignores the current user. Cached users supply names; otherwise the UI says “Unknown user”.

Each pulse expires locally after nine seconds using a monotonic clock; the gateway timestamp is not used as a local deadline. A new message from that author, selection change, session reset, or logout clears the indicator; message edits do not. A single expiry task is maintained for the selected conversation. The mock simulation remains available. Outbound typing notifications are not implemented.

Typing starts and message-create stops share a bounded last-state-per-user change. Their final order survives batching even when message upserts are coalesced. Every pulse carries the local channel-open generation, checked again at UI consumption; close/reopen clears queued state and rejects delivered older-generation batches. Activation-in-progress rejects pulses until the new channel subscription is installed. This is a local dispatch/selection guarantee, not a server-issued subscription nonce: the wire event itself has no such token.

Barrier regressions cover stale cached-name lookups, message stops and selection round trips/reset; a short injected lifetime verifies that finishing real selection cannot cancel the expiry task. Monotonic expiry, user caps, coalescing order, create-versus-edit classification and delivered batches after reopen have offline coverage. No live account was used.
