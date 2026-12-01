import AppKit
import Foundation
import UserNotifications

/// What a notification response asks the app to do. The mapping from a response to
/// one of these is pure, so it is testable without AppKit or UserNotifications.
public enum NotificationIntent: Equatable, Sendable {
    case open(channel: Snowflake, message: Snowflake)
    case reply(channel: Snowflake, text: String)
    case markRead(channel: Snowflake, message: Snowflake)
    case ignore
}

/// The category, action identifiers and user-info keys a posted notification carries.
public enum NotificationAction {
    public static let category = "PaneCordMessage"
    public static let reply = "PaneCordReply"
    public static let markRead = "PaneCordMarkRead"
    /// The system identifiers for a click and a dismissal.
    public static let open = "com.apple.UNNotificationDefaultActionIdentifier"
    public static let dismiss = "com.apple.UNNotificationDismissActionIdentifier"

    private static let guildKey = "guild"
    private static let channelKey = "channel"
    private static let messageKey = "message"

    /// Guild, channel and message ids only: no body, no author, no token.
    public static func userInfo(guild: Snowflake?, channel: Snowflake, message: Snowflake) -> [String: String] {
        var info = [channelKey: String(channel), messageKey: String(message)]
        if let guild { info[guildKey] = String(guild) }
        return info
    }

    /// The intent one response asks for. A payload without a channel and message id,
    /// an empty reply and an unknown action all do nothing.
    public static func intent(
        userInfo: [AnyHashable: Any],
        action: String,
        replyText: String? = nil
    ) -> NotificationIntent {
        guard let channel = id(userInfo[channelKey]), let message = id(userInfo[messageKey]) else { return .ignore }
        switch action {
        case open: return .open(channel: channel, message: message)
        case reply:
            let text = (replyText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? .ignore : .reply(channel: channel, text: text)
        case markRead: return .markRead(channel: channel, message: message)
        default: return .ignore
        }
    }

    private static func id(_ value: Any?) -> Snowflake? {
        guard let raw = value as? String, let id = Snowflake(raw), id != 0 else { return nil }
        return id
    }
}

/// Session-owned macOS notification center. The core decides which messages are
/// notification candidates; this service applies the local setting, foreground
/// suppression and response routing.
@MainActor
public final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    public static let shared = NotificationService()
    /// Called on the main actor for every response that asks for something.
    public var onAction: ((NotificationIntent) -> Void)?
    private var requestedAuthorization = false

    private override init() {
        super.init()
    }

    private var hasBundle: Bool { Bundle.main.bundleIdentifier != nil }

    public func requestAuthorization() {
        guard hasBundle, !requestedAuthorization else { return }
        requestedAuthorization = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([Self.category])
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    /// The category a posted notification uses: a reply field and a mark-as-read button.
    private static var category: UNNotificationCategory {
        let reply = UNTextInputNotificationAction(
            identifier: NotificationAction.reply,
            title: LocalizedString.string("notification.action.reply"),
            options: [],
            textInputButtonTitle: LocalizedString.string("notification.action.send"),
            textInputPlaceholder: LocalizedString.string("notification.action.replyPlaceholder")
        )
        let markRead = UNNotificationAction(
            identifier: NotificationAction.markRead,
            title: LocalizedString.string("notification.action.markRead"),
            options: []
        )
        return UNNotificationCategory(
            identifier: NotificationAction.category,
            actions: [reply, markRead],
            intentIdentifiers: [],
            options: []
        )
    }

    /// Pure delivery policy shared with tests.
    nonisolated static func shouldDeliver(
        _ event: IncomingNotification,
        selectedChannel: Snowflake?,
        enabled: Bool,
        appActive: Bool
    ) -> Bool {
        guard enabled, event.isDM || event.mentionsMe else { return false }
        if appActive, selectedChannel == event.channel { return false }
        return true
    }

    public func post(_ event: IncomingNotification, selectedChannel: Snowflake?) {
        guard hasBundle else { return }
        let enabled = UserDefaults.standard.object(forKey: "PaneCordDesktopNotifications") as? Bool ?? true
        guard Self.shouldDeliver(event, selectedChannel: selectedChannel,
                                 enabled: enabled, appActive: NSApp.isActive) else { return }
        UNUserNotificationCenter.current().add(Self.request(for: event))
    }

    static func request(for event: IncomingNotification) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = event.authorName
        content.body = event.content.isEmpty ? "Sent an attachment" : SpoilerParser.preview(event.content, mayBeTruncated: true)
        // NotificationDelivery plays the configured sound when the gate allows it.
        content.threadIdentifier = String(event.channel)
        content.categoryIdentifier = NotificationAction.category
        content.userInfo = NotificationAction.userInfo(guild: event.guild, channel: event.channel, message: event.message)
        return UNNotificationRequest(identifier: "\(event.channel)-\(event.message)",
                                     content: content, trigger: nil)
    }

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner]
    }

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let intent = NotificationAction.intent(
            userInfo: response.notification.request.content.userInfo,
            action: response.actionIdentifier,
            replyText: (response as? UNTextInputNotificationResponse)?.userText
        )
        guard intent != .ignore else { return }
        await MainActor.run {
            Self.shared.onAction?(intent)
        }
    }
}
