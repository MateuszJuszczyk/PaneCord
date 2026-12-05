# Developer mode

PaneCord reads the account's `developerMode` flag to show Copy ID actions.

## Behaviour

All five actions appear when `developerMode` is true. They are hidden when the
flag is false or the account has yet to report it.

## Layers

| Layer | Type | Behaviour |
|---|---|---|
| `AppModel` | `developerMode: Bool` | `userSettings?.developerMode ?? false` |
| `RowContext` | `developerMode: Bool` | passed from `ChatView` and `PinnedMessagesView` |
| `MessageRowView` | context menu | `Copy Message ID` after a divider, only in developer mode |
| `ChannelSidebar` | channel context menu | `Copy Channel ID` after a divider, only in developer mode |
| `FriendsView` | friend context menu | `Copy ID` on a friend |
| `UserProfileView` | profile popover | `Copy User ID` on profiles opened from friends, server members, or message rows, including pinned messages |
| `SidebarMoreMenu` | server dropdown | `Copy Server ID` above the leave action |

The copy actions write the snowflake as a decimal string to the general
pasteboard.

## Verification

The Swift tests cover the account flag and its effect on the message row
context. Visual and live-account checks remain pending.
