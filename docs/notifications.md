# Notifications

For each incoming message from another account, the core checks the guild and channel settings already held in its account cache. READY, gateway settings updates and confirmed settings writes feed that cache. The candidate carries one desktop eligibility flag to `AppSession`. Delivery makes no HTTP request.

- **Message level.** PaneCord uses the channel's explicit level first. A missing or inherited level falls back to the channel's confirmed parent category, then to the guild. A category must be the channel's direct parent in the same guild. A thread's containing channel does not qualify as a category. If the effective level is unknown, the local switches decide. [Discord notification overrides](https://support.discord.com/hc/en-us/articles/218892547--Mobile-Notifications-Settings-101)
- **Mute.** An active channel or category mute silences desktop candidates. An active guild mute permits only an unsuppressed broadcast mention (`@everyone` or `@here`), subject to the message level. A timed mute ends at its server deadline. [Discord notification settings](https://support.discord.com/hc/en-us/articles/215253258-Notifications-Settings-101) · [Discord category mutes](https://support.discord.com/hc/en-us/articles/115001580171-Channel-Categories-101)
- **Mentions.** A role ping requires a match between the message's `mention_roles` and the account's known roles in that guild. Suppress Roles and Suppress Everyone silence their respective pings when enabled on the guild, category or channel. A direct mention or another unsuppressed ping in the same message still counts. The inbox records every direct mention. A ping for everyone or a role is left out when the channel or category is muted, when it is suppressed, or for a role when the server is muted. [Discord mention settings](https://support.discord.com/hc/en-us/articles/218892547--Mobile-Notifications-Settings-101)

`AppModel.handleNotification` records guild mentions in the inbox before desktop delivery. `NotificationDelivery` checks the eligibility flag, then applies the local kind, presence, master and foreground switches. A direct message uses the local DM switch even when it also mentions the account. The sound switch controls the single Ping played by the app.

Loaded server history uses the same recipient-role matching as live messages. It backfills personal mentions, broadcasts and matching role pings as read. For older messages the match reflects the roles available in the current account cache. DMs keep their own sidebar unread state.

## Preferences

`NotificationPreferencesStore` keeps each switch under its own `UserDefaults` key, so the settings toggles and the delivery path read the same value and a key that was never written falls back to the documented default. Mentions and direct messages are on, other guild messages are off, Do Not Disturb is respected, the sound is on and the dock badge is on.

## Dock badge

`NotificationBadge` counts unread pings: a guild contributes its channels' mention counts, and a direct message is always a ping, so an unread one with no mention count still contributes one. A direct message that does carry a mention count contributes the count, not the count plus one. The label is nil at zero, the number up to 99, then `99+`, so the tile never has to fit a five-digit number.

`DockBadge` writes the label to `NSApp.dockTile.badgeLabel`. It remembers both the last count and the last applied label: the count lets the settings toggle redraw without a new one, and the label keeps a refresh that changes nothing from touching AppKit. `AppModel.refreshDockBadge()` runs at the end of every read-state application and after marking a scope read, so the badge follows the sidebar.

## Not covered

- Automated checks cover the settings projection, delivery decisions, sound requests and action routing. Native banners and audible playback have not been verified against a live account.
- The dock badge was never seen on screen, because screen capture is unavailable in this environment.
- The badge counts pings, not unread messages, so a guild with unread chatter and no mentions adds nothing to it.
- A guild's contribution comes from the channels the client has loaded, so a guild whose channels were never fetched contributes nothing.
- No per-server badge, no badge on the menu-bar item, and no notification grouping beyond the channel thread identifier.
