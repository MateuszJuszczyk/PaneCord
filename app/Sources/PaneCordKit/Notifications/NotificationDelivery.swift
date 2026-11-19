import AppKit
import Foundation
import UserNotifications

/// Applies the gate in front of the session-owned notification center: the gate decides,
/// the existing service posts, and the sound plays only when the gate asks for it.
@MainActor
public struct NotificationDelivery {
    /// Posts a mention or a direct message through the existing service.
    public var post: (IncomingNotification, Snowflake?) -> Void
    /// Posts a guild message the gate allows. The service only posts mentions and direct
    /// messages, so the remaining kind needs its own request.
    public var postGuildMessage: (IncomingNotification) -> Void
    public var playSound: () -> Void
    /// Whether the app is frontmost, which the service uses to suppress the channel the
    /// user is reading.
    public var appActive: () -> Bool
    /// The master desktop-notification switch, which the service also applies.
    public var enabled: () -> Bool

    public init(
        post: @escaping (IncomingNotification, Snowflake?) -> Void,
        postGuildMessage: @escaping (IncomingNotification) -> Void,
        playSound: @escaping () -> Void,
        appActive: @escaping () -> Bool,
        enabled: @escaping () -> Bool
    ) {
        self.post = post
        self.postGuildMessage = postGuildMessage
        self.playSound = playSound
        self.appActive = appActive
        self.enabled = enabled
    }

    public static let live = NotificationDelivery(
        post: { NotificationService.shared.post($0, selectedChannel: $1) },
        postGuildMessage: { GuildNotificationPoster.post($0) },
        playSound: { NotificationSound.play() },
        appActive: { NSApp?.isActive ?? false },
        enabled: {
            UserDefaults.standard.object(forKey: NotificationPreferencesStore.desktopNotificationsKey) as? Bool ?? true
        }
    )

    /// Gates one candidate and delivers it. Returns what the gate decided.
    @discardableResult
    public func deliver(
        _ event: IncomingNotification,
        selectedChannel: Snowflake?,
        presence: PresenceStatus,
        preferences: NotificationPreferences
    ) -> NotificationDecision {
        let kind = NotificationKind(event)
        let decision = NotificationGate(presence: presence, preferences: preferences, kind: kind).decision
        guard decision.delivers, enabled() else { return decision }
        // The service suppresses the channel the user is reading while the app is active,
        // so a banner that never appears stays silent too.
        let quiet = appActive() && selectedChannel == event.channel
        switch kind {
        case .mention, .directMessage:
            post(event, selectedChannel)
        case .guildMessage:
            guard !quiet else { return decision }
            postGuildMessage(event)
        }
        if decision.playsSound, !quiet { playSound() }
        return decision
    }
}

/// A guild message the gate allows. The session-owned service only posts mentions and
/// direct messages, so this builds the same request shape for the remaining kind.
@MainActor
enum GuildNotificationPoster {
    static func post(_ event: IncomingNotification) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = event.authorName
        content.body = event.content.isEmpty ? "Sent an attachment" : SpoilerParser.preview(event.content, mayBeTruncated: true)
        content.threadIdentifier = String(event.channel)
        content.categoryIdentifier = NotificationAction.category
        content.userInfo = NotificationAction.userInfo(guild: event.guild, channel: event.channel, message: event.message)
        let request = UNNotificationRequest(identifier: "\(event.channel)-\(event.message)",
                                            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
