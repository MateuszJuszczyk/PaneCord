import AppKit
import SwiftUI

/// The optional menu bar item. Off until the person turns it on in Settings.
public enum MenuBarItem {
    public static let key = "PaneCordMenuBarExtra"
    /// The main window's scene identifier.
    public static let mainWindow = "main"

    /// With the item shown, closing the window leaves PaneCord running behind it.
    public static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: key) }

    static var statuses: [(title: String, status: PresenceStatus)] {
        [(LocalizedString.string("sidebar.panel.online"), .online), (LocalizedString.string("sidebar.panel.idle"), .idle),
         (LocalizedString.string("sidebar.panel.dnd"), .dnd), (LocalizedString.string("sidebar.panel.invisible"), .offline)]
    }

    /// Brings the existing window forward, or opens one: asking a window group to open
    /// would otherwise make a second window each time.
    @MainActor public static func showMainWindow(_ openWindow: OpenWindowAction) {
        // A hidden app reports its windows as invisible, so unhide before looking.
        if NSApp.isHidden { NSApp.unhide(nil) }
        let existing = NSApp.windows.first {
            $0.identifier?.rawValue.hasPrefix(mainWindow) == true && ($0.isVisible || $0.isMiniaturized)
        }
        if let existing {
            if existing.isMiniaturized { existing.deminiaturize(nil) }
            existing.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: mainWindow)
        }
        NSApp.activate()
    }

    /// Changes the presence and keeps whatever custom status is set.
    @MainActor static func choose(_ status: PresenceStatus, in model: AppModel) async {
        await model.setPresence(status, customStatus: model.currentUser?.customStatusText)
    }
}

/// The icon in the menu bar, with the unread ping count and live voice state beside it.
public struct MenuBarLabel: View {
    let model: AppModel?

    public init(model: AppModel?) { self.model = model }

    public var body: some View {
        let count = model?.notificationBadge.count ?? 0
        let inVoice = model?.isInVoice == true
        let voiceSymbol = model?.voice.deafened == true
            ? "speaker.slash.fill"
            : model?.voice.muted == true ? "mic.slash.fill" : "mic.fill"
        HStack(spacing: 3) {
            if inVoice {
                Image(systemName: voiceSymbol)
            } else {
                Image(systemName: count > 0 ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right")
            }
            if let label = NotificationBadge(count: count).label { Text(label) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel(inVoice: inVoice, count: count))
    }

    private func accessibilityLabel(inVoice: Bool, count: Int) -> String {
        var parts: [String] = []
        if inVoice {
            let channel = model?.voice.channelName ?? ""
            parts.append(channel.isEmpty
                ? LocalizedString.string("sidebar.dm.callActive")
                : "\(LocalizedString.string("sidebar.dm.callActive")): \(channel)")
        }
        if count > 0 {
            parts.append(LocalizedString.string("menubar.mentions", count))
        }
        return parts.isEmpty ? "PaneCord" : parts.joined(separator: ", ")
    }
}

/// The menu itself: live call controls, unread count, status, ways back into the app, and Quit.
public struct MenuBarMenu: View {
    let model: AppModel?
    @Environment(\.openWindow) private var openWindow

    public init(model: AppModel?) { self.model = model }

    public var body: some View {
        if let model {
            if model.isInVoice {
                let channel = model.voice.channelName
                Text(channel.isEmpty
                    ? LocalizedString.string("sidebar.dm.callActive")
                    : "\(LocalizedString.string("sidebar.dm.callActive")): \(channel)")
                Button(LocalizedString.string(model.voice.muted ? "sidebar.panel.unmute" : "sidebar.panel.mute")) {
                    model.toggleMute()
                }
                .disabled(!model.canToggleVoiceMute)
                Button(LocalizedString.string(model.voice.deafened ? "sidebar.panel.undeafen" : "sidebar.panel.deafen")) {
                    model.toggleDeafen()
                }
                Button(LocalizedString.string("voice.panel.disconnect")) {
                    model.disconnectVoice()
                }
                Divider()
            }
            let count = model.notificationBadge.count
            Text(count > 0 ? LocalizedString.string("menubar.mentions", count) : LocalizedString.string("menubar.noMentions"))
            Divider()
            Picker(LocalizedString.string("menubar.status"), selection: Binding(
                get: { model.currentUser?.status ?? .unknown },
                set: { status in Task { await MenuBarItem.choose(status, in: model) } }
            )) {
                ForEach(MenuBarItem.statuses, id: \.status) { Text($0.title).tag($0.status) }
            }
        } else {
            Text(LocalizedString.string("menubar.signedOut"))
        }
        Divider()
        Button(LocalizedString.string("menubar.open")) { MenuBarItem.showMainWindow(openWindow) }
        if let model {
            Button(NavigationCommand.quickSwitcher.title) {
                MenuBarItem.showMainWindow(openWindow)
                model.isQuickSwitcherPresented = true
            }
        }
        Divider()
        Button(LocalizedString.string("menubar.quit")) { NSApp.terminate(nil) }
    }
}
