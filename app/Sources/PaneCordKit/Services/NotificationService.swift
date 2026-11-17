import AppKit
import Foundation
import UserNotifications

/// Session-owned macOS notification center. The core decides which messages are
/// notification candidates; this service applies the local setting, foreground
/// suppression and click routing.
@MainActor
public final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    public static let shared = NotificationService()
    /// Called on the main actor when the user clicks a notification.
    public var onOpen: ((Snowflake, Snowflake?) -> Void)?
    private var requestedAuthorization = false

    private override init() {
        super.init()
    }

    private var hasBundle: Bool { Bundle.main.bundleIdentifier != nil }

    public func requestAuthorization() {
        guard hasBundle, !requestedAuthorization else { return }
        requestedAuthorization = true
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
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
        let content = UNMutableNotificationContent()
        content.title = event.authorName
        content.body = event.content.isEmpty ? "Sent an attachment" : SpoilerParser.preview(event.content, mayBeTruncated: true)
        content.sound = .default
        content.threadIdentifier = String(event.channel)
        content.userInfo = ["channel": String(event.channel), "message": String(event.message)]
        let request = UNNotificationRequest(identifier: "\(event.channel)-\(event.message)",
                                            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let info = response.notification.request.content.userInfo
        guard let raw = info["channel"] as? String, let channel = UInt64(raw) else { return }
        let message = (info["message"] as? String).flatMap(UInt64.init)
        await MainActor.run {
            Self.shared.onOpen?(channel, message)
        }
    }
}
