import Foundation

/// The five notification preferences in `UserDefaults`. Each switch has its own key so
/// the settings toggles and the delivery path read the same value, and a key that was
/// never written falls back to the documented default.
public struct NotificationPreferencesStore {
    /// The master switch the settings pane and the notification service share. It is not
    /// one of the five gates: it turns desktop notifications off altogether.
    public static let desktopNotificationsKey = "PaneCordDesktopNotifications"
    public static let mentionKey = "PaneCordNotifyOnMention"
    public static let directMessageKey = "PaneCordNotifyOnDirectMessage"
    public static let guildMessageKey = "PaneCordNotifyOnGuildMessage"
    public static let whileDoNotDisturbKey = "PaneCordNotifyWhileDoNotDisturb"
    public static let soundKey = "PaneCordNotificationSound"
    /// The dock badge is not one of the five gates: it decides whether the unread ping
    /// count is drawn on the app icon at all.
    public static let badgeKey = "PaneCordNotificationBadge"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> NotificationPreferences {
        let fallback = NotificationPreferences()
        return NotificationPreferences(
            notifyOnMention: bool(Self.mentionKey, fallback.notifyOnMention),
            notifyOnDirectMessage: bool(Self.directMessageKey, fallback.notifyOnDirectMessage),
            notifyOnGuildMessage: bool(Self.guildMessageKey, fallback.notifyOnGuildMessage),
            notifyWhileDoNotDisturb: bool(Self.whileDoNotDisturbKey, fallback.notifyWhileDoNotDisturb),
            playSound: bool(Self.soundKey, fallback.playSound)
        )
    }

    public func save(_ preferences: NotificationPreferences) {
        defaults.set(preferences.notifyOnMention, forKey: Self.mentionKey)
        defaults.set(preferences.notifyOnDirectMessage, forKey: Self.directMessageKey)
        defaults.set(preferences.notifyOnGuildMessage, forKey: Self.guildMessageKey)
        defaults.set(preferences.notifyWhileDoNotDisturb, forKey: Self.whileDoNotDisturbKey)
        defaults.set(preferences.playSound, forKey: Self.soundKey)
    }

    private func bool(_ key: String, _ fallback: Bool) -> Bool {
        defaults.object(forKey: key) as? Bool ?? fallback
    }

    /// Whether the dock badge is drawn. On by default, like the sound.
    public func badgeEnabled() -> Bool {
        bool(Self.badgeKey, true)
    }
}
