import AppKit
import Foundation

/// The dock badge: the number of unread pings across every guild and direct message.
/// Pure, so the counting and the label are testable without AppKit.
public struct NotificationBadge: Equatable, Sendable {
    public var count: Int

    public init(count: Int) {
        self.count = max(0, count)
    }

    /// Nil at zero, the number up to 99, then `99+` — the cap Discord uses, so the tile
    /// never has to fit a five-digit number.
    public var label: String? {
        guard count > 0 else { return nil }
        return count > 99 ? "99+" : String(count)
    }

    /// Sums the pings the sidebar already knows about. A guild contributes its channels'
    /// mention counts; a direct message is always a ping, so an unread one with no mention
    /// count still contributes one.
    public static func count(guilds: [Guild], directMessages: [PrivateChannel]) -> Int {
        let guildPings = guilds.reduce(0) { $0 + $1.mentionCount }
        let directPings = directMessages.reduce(0) { $0 + max($1.mentionCount, $1.hasUnread ? 1 : 0) }
        return guildPings + directPings
    }
}

/// Puts the badge on the dock tile. The last count is remembered so the settings toggle can
/// redraw without a new count, and the applied label is remembered so a refresh that changes
/// nothing does not touch AppKit.
@MainActor
public enum DockBadge {
    private static var count = 0
    private static var applied: String?

    /// Records the current ping count and draws it, honouring the preference.
    public static func update(count: Int) {
        self.count = max(0, count)
        refreshPreference()
    }

    /// Redraws from the remembered count, so turning the badge off clears it at once and
    /// turning it back on restores it without waiting for the next unread change.
    public static func refreshPreference() {
        let enabled = NotificationPreferencesStore().badgeEnabled()
        apply(enabled ? NotificationBadge(count: count).label : nil)
    }

    static func apply(_ label: String?) {
        guard label != applied else { return }
        applied = label
        NSApp?.dockTile.badgeLabel = label
    }

    /// Test seam: forget what was applied, so a test can observe the next call.
    static func reset() {
        count = 0
        applied = nil
    }
}
