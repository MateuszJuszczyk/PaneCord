# Quick switcher

⌘K builds a local snapshot once when opened. It combines direct messages and cached guild channels with channel and thread metadata already received by the core, including guilds not yet visited. Searches and ranking run against that snapshot without a request for each keystroke or an account-wide channel fetch. Open the switcher again to refresh it.

Denied channels are excluded; unknown visibility follows the same conservative policy as channel navigation (it is not treated as an explicit denial). Results are limited to messageable channels and locally known metadata. A partial notice indicates that a guild's projection is missing or incomplete; even a received projection is not proof that every possible channel or thread is known. Threads can only be opened when their metadata is available to navigation. If a result becomes unavailable, the switcher reports that instead of claiming it opened the requested channel.

Queries match channel titles and server-plus-channel names. Explicitly absent guilds discard stale cached rows. Keyboard opening and native focus still require runtime verification; model tests cover received unvisited channels, private channels, conservative visibility, duplicates, cancelled builds and known guild removal.
