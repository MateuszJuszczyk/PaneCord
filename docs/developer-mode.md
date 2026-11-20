# Developer mode

Discord's developer mode is a single account flag, `developerMode`, whose only
visible effect is revealing the copy-id entries in context menus. PaneCord stored
the flag and applied nothing, and one copy-id entry (on a friend row) was shown
unconditionally.

**Status: implemented, offline-tested, not verified against a live account.**
The flag name is the one the official client sends. The menus were never seen on
screen — screen capture is unavailable in this environment.

## Behaviour

| `developerMode` | Copy Message ID | Copy Channel ID | Copy ID on a friend |
|---|---|---|---|
| `true` | shown | shown | shown |
| `false` or unreported | hidden | hidden | hidden |

An unreported flag hides the entries. Developer mode is a debugging aid, so the
safe default is off.

## Layers

| Layer | Type | Behaviour |
|---|---|---|
| `AppModel` | `developerMode: Bool` | `userSettings?.developerMode ?? false` |
| `RowContext` | `developerMode: Bool` | passed from `ChatView` and `PinnedMessagesView` |
| `MessageRowView` | context menu | `Copy Message ID` after a divider, only in developer mode |
| `ChannelSidebar` | channel context menu | `Copy Channel ID` after a divider, only in developer mode |
| `FriendsView` | friend context menu | the existing `Copy ID` is now gated |

The copy entries write the snowflake as a decimal string to the general
pasteboard, which is what Discord's own client does.

## Not covered

- Developer mode in Discord also shows raw JSON in some places and enables the
  gateway debug console. PaneCord has neither, so the flag reveals only the copy
  entries.
- Nothing was verified against a live account; the flag name comes from the
  official client, not from a captured session.
- The UI was never visually verified. The build and tests prove the flag reaches
  the menus; they do not prove the menus look right.
