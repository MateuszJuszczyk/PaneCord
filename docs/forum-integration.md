# Forum integration

The sidebar opens guild forums in a dedicated post list. Active posts use per-forum search pages of up to 25 rows, up to 200 posts. The public archive uses its own advancing timestamp cursor. Opening a post registers the returned thread with AppModel and displays its messages through the existing chat pipeline.

Active cards put pinned posts first and order each group by latest activity. When the search response includes the original post, the card can preview it without individual history requests. Only original messages for visible threads on that page are eligible. If search is unavailable and the first page uses the guild's active thread list, cards still show available pin flags.

The open forum applies Gateway activity to its active cards. A reply can move its post immediately. Counts come from Discord's thread metadata, including a reported zero. The client groups updates before fetching current metadata for a loaded post or a newly active thread. Newer activity takes precedence when a pending page arrives, and the page cursor continues from the server's offset.

If Discord revokes access, the active list removes the card and its starter preview. A later visibility update queues a scoped thread read. The card stays hidden until that read succeeds, including during a manual refresh or an overlapping page request. Refreshes preserve pending activity, and a deletion clears the latest-message floor while confirmation is pending.

The forum composer loads the current channel metadata through HTTP/FFI, displays available tags, enforces REQUIRE_TAG, and supports up to five non-moderator tags. The bridge re-fetches metadata before mutation and validates the guild, parent type and tag set. Creation sends the title, first message and tags in one single-attempt POST; mentions are disabled in that initial message. The returned public thread must match the requested parent and guild before it is exposed to Swift. After acceptance the active list reloads and an explicit Open post action is shown. Errors advise refreshing before another attempt because ambiguous writes are never automatically replayed.

The lifecycle owner deduplicates pending creation and rejects results after view cancellation. List pages and metadata loads have independent request fences. The mock stores new posts in its thread list and stores the actual first message in the thread history. Existing rename/archive/join/leave actions also accept a forum as parent.

Protocol references: [Discord channel API](https://docs.discord.com/developers/resources/channel), including Start Thread in Forum or Media Channel, Forum Tag and Channel Flags; cross-checked against discord.py-self `discord/http.py` at revision `2ba64a9a997e151a9c259984e0a179b1fdf4aff4`. Official bot documentation alone does not establish user-account interoperability.

Remaining for the post list: pin and unpin actions, starter previews in the archive and verification of Gateway delivery with a signed-in Discord account. The restricted composer intentionally does not offer moderator tags, even to moderators, until that permission path is implemented.
