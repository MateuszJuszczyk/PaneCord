# PaneCord interface

Preserve the existing native system visual language. SwiftUI navigation and controls, AppKit NSTableView message list, system fonts and native focus behavior. Light/dark/system appearance. Neutral backgrounds, primary/secondary system text; Liquid Glass belongs to navigation and actionable controls (toolbar, composer, send button, inline status banners).

## Window translucency

The window is lightly translucent: its background is a real behind-window material (`NSVisualEffectView`, `.behindWindow`, `.underWindowBackground`), so the desktop tints the whole window. Each column adds a neutral veil from `SurfaceLevel` (DesignSystem/Translucency.swift):

- Sidebar (guild rail, channels/DMs, user panel): no veil. System sidebar glass over the window material. The most translucent region.
- Member list inspector: light veil (window background color, about 35%).
- Chat: reading veil (text background color, about 70%). Translucent, but clearly less than the sidebar, so message text stays readable. The AppKit message list draws no fills of its own.

Only system colors are used for veils (white/near-black per appearance). No gradients, no tinted glass except the accent send button. Reduce Transparency makes the veils opaque (the system material also goes opaque); Increase Contrast thickens them to about 90%. Presence dots are true cut-outs so they read on any surface.

## Sign-in

Sign-in extends this world: centered app name and sign-in title, a high-contrast QR code on a white quiet zone, clear status, mobile instructions, retry action and inline errors. No wallpaper, marketing layout, decorative gradients or additional palette. Keep QR codes sharp and unfiltered. Native keyboard navigation and accessibility labels remain available.
