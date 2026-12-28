# PaneCord interface

Preserve the existing native system visual language. SwiftUI navigation and controls, AppKit NSTableView message list, system fonts and native focus behavior. Light/dark/system appearance. Neutral backgrounds, primary/secondary system text; Liquid Glass belongs to navigation and actionable controls (toolbar, composer, send button, inline status banners).

## Window translucency

The window is lightly translucent: its background is a real behind-window material (`NSVisualEffectView`, `.behindWindow`; `.hudWindow` in light mode, `.fullScreenUI` in dark mode), so the desktop tints the whole window. Each column adds a neutral veil from `SurfaceLevel` (DesignSystem/Translucency.swift):

- Sidebar (guild rail, channels/DMs, user panel): no veil in light mode, a thin near-black veil in dark mode. System sidebar glass over the window material. The most translucent region.
- Member list inspector: light veil (window background color, about 35%).
- Chat: reading veil (text background color, about 70%). Translucent, but clearly less than the sidebar, so message text stays readable. The AppKit message list draws no fills of its own.

Veils are neutral: system colors in light mode, near-black in dark mode (chat 68% black, sidebar 24%), so text contrast is high and Liquid Glass stands out while the wallpaper still tints the window, also when it is inactive. No gradients, no tinted glass except the accent send button. Reduce Transparency makes the veils opaque and replaces the material with a solid window background; Increase Contrast thickens them to about 90%. Presence dots are true cut-outs so they read on any surface.

The same shared `WindowBackground` and `SurfaceLevel` chrome covers every secondary surface: the Settings window (sidebar + content), the sign-in, password and account-switching screens, Downloads, Report Problem and Keyboard Shortcuts. `VibrancyMaterial` is the one place that maps a context to its `NSVisualEffectView` material, and each window uses one behind-window effect view. Popovers, sheets and menus rely on the system's own vibrancy. Composer and controls stay on Liquid Glass instead of stacking a second material.

## Sidebar header and finder

- **Titlebar row.** The sidebar draws its own row inside the transparent titlebar band: the server name (or "Direct Messages") in bold right after the traffic lights, vertically centered with them, one line, truncated with "…"; then a glass "more options" capsule (`ellipsis` + small chevron) just before the system sidebar toggle. The slot is fixed, so switching servers only crossfades the text. The title also drags the window. There is no separate guild header row in the list. SwiftUI places sidebar toolbar items in the detail section on macOS, which is why the row is drawn by the sidebar (`SidebarTitleBar.swift`) rather than declared as toolbar items.
- **More options menu.** Server: online count (mock only), Mark as Read, Copy Server ID; Invite People, Notification Settings and Leave Server are visible but disabled until the core supports them. Home: Mark All as Read.
- **Finder field.** Directly under the titlebar row, at the top of both the DM list and a server's channel list, sits "Find or start a conversation", a Liquid Glass capsule (`.glassEffect(.regular.interactive(), in: .capsule)`) with a ⌘K hint. It is a button that opens the quick switcher, not a live text field, so focusing it never shifts the sidebar. It stays at the same place across Home/server switches.

## Guild rail hover label

Hovering a server, folder, the Home button or "Add a Server" shows its name in a Liquid Glass capsule to the right of the icon (folders: their name, or the comma-joined server names when unnamed). It replaces the system `.help` tooltip.

- One shared pill (`RailTooltip.swift`) drawn over the whole sidebar, outside the rail's scroll view, so it is never clipped.
- It fades and scales in (spring, about 0.2 s) after a 140 ms hover delay. Moving to another icon glides the same pill there instead of hiding and re-showing it. A 90 ms grace period bridges the gap between icons, and for 450 ms after hiding the next label appears without delay.
- Vertical movement is a transform (`offset`), so gliding does not re-lay out the sidebar. It follows the icon when the rail scrolls.
- Reduce Motion: no scale and no glide, opacity only. Reduce Transparency is handled by the system glass.

## Message search

- The toolbar search control (top right, initially an icon that expands into a field) searches messages in the current context: the whole server in a guild, or the open DM / group DM at Home. Its prompt says so ("Search PaneCord", "Search @Name"). ⌘F expands and focuses it; Escape collapses it and clears the query. ⌘K stays with the quick switcher.
- Typed filters (`from:`, `in:`, `has:link|image|file|embed`, `before:`/`after:` with `yyyy-mm-dd`) are parsed into `SearchQuery`. Search suggestions complete keys and values (people, channels, kinds).
- Submitting opens the results panel in the inspector column, in place of the member list. Both share one column width and one `.panel` veil, so switching between them crossfades the content without moving the chat column or doubling the veil.
- The panel shows the result count, the filters as removable glass chips (they morph when one is removed), then the results: avatar, name, timestamp, a plain-text excerpt with matches highlighted, and a `#channel` heading for server-wide results. While a new query loads, the previous results stay visible and dimmed, without a spinner flash.
- Clicking a result opens its conversation. Jumping to and highlighting the message itself is still TODO: the timeline cannot load around an arbitrary message yet. Esc, the close button or clearing the field closes the panel. The member list button switches back to members.
- When the client cannot search (the real session, for now), the panel shows a calm "Search not available yet" state instead of an error banner.

## Sign-in

Sign-in extends this world: centered app name and sign-in title, a high-contrast QR code on a white quiet zone, clear status, mobile instructions, retry action and inline errors. No wallpaper, marketing layout, decorative gradients or additional palette. Keep QR codes sharp and unfiltered. Native keyboard navigation and accessibility labels remain available.

## Pinned messages

The pin toolbar button opens a channel-scoped popover with loading, retry and empty states. Pins are read-only; jumping to a message and pin management are not yet available.

## Opening speed

⌘K and ⌘, answer on the next frame. The quick switcher is an overlay inside the window, drawn ahead of time and only revealed by the shortcut. The settings window is prepared shortly after launch, loads account data only once it is on screen, always opens in front of the main window, and leaves the screen before its content is torn down. Neither uses an opening animation.

## Channel notification settings

The toolbar bell opens a server-channel popover. It reads the projected settings before allowing changes, presents unknown and error states with retry, and saves message level and mute changes independently. Direct messages are unsupported.

## Search focus and trailing controls

The four channel actions and search sit at the right window edge. A native flexible spacer is anchored to the actions’ hosting item by view ancestry, with a marked spacer reused across relayouts; no visible label is inspected. Search expands with a short smooth transition (disabled with Reduce Motion) and takes focus once attached to the window. Losing focus collapses it unless a nonempty query has an open results panel. Escape or clearing the query collapses it and closes results. Verified in a separate mock bundle in light and dark appearance, including sidebar and inspector toggles and window resize.

## Optional appearance preferences

The default remains system appearance and accent with neutral Liquid Glass. Settings additionally offers blue, purple and green system accents, a glass/opaque background preference, density, and Reset to Defaults. Opaque uses system window/text background colors rather than a tinted wallpaper. Reduce Transparency and Increase Contrast retain precedence. This extends the user’s latest customization brief while preserving the default visual identity.
