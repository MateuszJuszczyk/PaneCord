# Notifications

A candidate notification is gated before anything is posted. `NotificationGate` is pure: it takes the account's presence, the five preferences and the kind of message, and returns a `NotificationDecision` with `delivers` and `playsSound`. A suppressed candidate never plays a sound.

The kind is derived from the event, not from the caller: a direct message that also mentions the account counts as a direct message, a guild message that mentions the account counts as a mention, and everything else is a guild message. The kind's switch decides first, then Do Not Disturb suppresses everything the `notifyWhileDoNotDisturb` override does not re-enable.

`NotificationDelivery` applies the gate in front of the session-owned notification center. It also suppresses the channel the user is reading while the app is active, so a banner that never appears stays silent too. The master desktop switch is applied on top of the gate, not instead of it.

## Preferences

`NotificationPreferencesStore` keeps each switch under its own `UserDefaults` key, so the settings toggles and the delivery path read the same value and a key that was never written falls back to the documented default. Mentions and direct messages are on, other guild messages are off, Do Not Disturb is respected, the sound is on and the dock badge is on.

## Dock badge

`NotificationBadge` counts unread pings: a guild contributes its channels' mention counts, and a direct message is always a ping, so an unread one with no mention count still contributes one. A direct message that does carry a mention count contributes the count, not the count plus one. The label is nil at zero, the number up to 99, then `99+`, so the tile never has to fit a five-digit number.

`DockBadge` writes the label to `NSApp.dockTile.badgeLabel`. It remembers both the last count and the last applied label: the count lets the settings toggle redraw without a new one, and the label keeps a refresh that changes nothing from touching AppKit. `AppModel.refreshDockBadge()` runs at the end of every read-state application and after marking a scope read, so the badge follows the sidebar.

## Not covered

- Nothing was verified against a live account, and no notification was ever delivered or heard: the gate, the counting and the label are covered by pure tests only.
- The dock badge was never seen on screen, because screen capture is unavailable in this environment.
- The badge counts pings, not unread messages, so a guild with unread chatter and no mentions adds nothing to it.
- A guild's contribution comes from the channels the client has loaded, so a guild whose channels were never fetched contributes nothing.
- No per-server badge, no badge on the menu-bar item, and no notification grouping beyond the channel thread identifier.
