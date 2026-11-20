import PaneCordCore
import SwiftUI

public struct SettingsView: View {
    public init() {}
    public var body: some View {
        TabView {
            Tab(LocalizedString.string("settings.tab.account"), systemImage: "person.crop.circle") { MyAccountPane() }
            Tab(LocalizedString.string("settings.tab.privacy"), systemImage: "hand.raised") { PrivacyPane() }
            Tab(LocalizedString.string("sessions.tab"), systemImage: "laptopcomputer.and.iphone") { SessionsPane() }
            Tab(LocalizedString.string("settings.tab.appearance"), systemImage: "paintpalette") { AppearancePane() }
            Tab(LocalizedString.string("settings.tab.notifications"), systemImage: "bell") { NotificationsPane() }
            Tab(LocalizedString.string("settings.tab.voiceVideo"), systemImage: "waveform") { VoiceVideoPane() }
            Tab(LocalizedString.string("settings.tab.language"), systemImage: "globe") { LanguagePane() }
            Tab(LocalizedString.string("settings.tab.about"), systemImage: "info.circle") { AboutPane() }
        }
        .frame(width: 560)
    }
}

private struct NotificationsPane: View {
    @AppStorage(NotificationPreferencesStore.desktopNotificationsKey) private var enabled = true
    @AppStorage(NotificationPreferencesStore.mentionKey) private var notifyOnMention = true
    @AppStorage(NotificationPreferencesStore.directMessageKey) private var notifyOnDirectMessage = true
    @AppStorage(NotificationPreferencesStore.guildMessageKey) private var notifyOnGuildMessage = false
    @AppStorage(NotificationPreferencesStore.whileDoNotDisturbKey) private var notifyWhileDoNotDisturb = false
    @AppStorage(NotificationPreferencesStore.soundKey) private var playSound = true
    @AppStorage(NotificationPreferencesStore.badgeKey) private var showBadge = true

    var body: some View {
        Form {
            Section(LocalizedString.string("settings.notifications.section")) {
                Toggle(LocalizedString.string("settings.notifications.enable"), isOn: $enabled)
                Text(LocalizedString.string("settings.notifications.detail"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(LocalizedString.string("settings.notifications.gatesSection")) {
                Toggle(LocalizedString.string("settings.notifications.mentions"), isOn: $notifyOnMention)
                Toggle(LocalizedString.string("settings.notifications.directMessages"), isOn: $notifyOnDirectMessage)
                Toggle(LocalizedString.string("settings.notifications.guildMessages"), isOn: $notifyOnGuildMessage)
                Toggle(LocalizedString.string("settings.notifications.whileDoNotDisturb"), isOn: $notifyWhileDoNotDisturb)
                Toggle(LocalizedString.string("settings.notifications.sound"), isOn: $playSound)
                Toggle(LocalizedString.string("settings.notifications.badge"), isOn: $showBadge)
            }
        }
        .formStyle(.grouped)
        .frame(height: 420)
        // The badge is drawn by the dock, not by this pane, so the toggle redraws it here
        // rather than waiting for the next unread change.
        .onChange(of: showBadge) { _, _ in DockBadge.refreshPreference() }
    }
}

private struct AppearancePane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section(LocalizedString.string("settings.appearance.section")) {
                Picker(LocalizedString.string("settings.appearance.mode"), selection: $model.appearance.mode) {
                    ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker(LocalizedString.string("settings.appearance.accent"), selection: $model.appearance.accent) {
                    ForEach(AccentChoice.allCases) { Text($0.title).tag($0) }
                }
                Picker(LocalizedString.string("settings.appearance.background"), selection: $model.appearance.background) {
                    ForEach(BackgroundStyle.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(LocalizedString.string("settings.appearance.contrastNote"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(LocalizedString.string("settings.appearance.layoutSection")) {
                Picker(LocalizedString.string("settings.appearance.density"), selection: $model.appearance.density) {
                    ForEach(Density.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Section {
                Button(LocalizedString.string("settings.appearance.reset")) { model.appearance = AppearanceSettings() }
            }
        }
        .formStyle(.grouped)
        .frame(height: 390)
    }
}

private struct AboutPane: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.stack.3d.up.fill").font(.system(size: 44)).foregroundStyle(.tint)
            Text("PaneCord").font(.title.bold())
            Text(BuildInfo(bundle: .main).displayString)
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Text(LocalizedString.string("settings.about.tagline")).multilineTextAlignment(.center).foregroundStyle(.secondary)
            Text(LocalizedString.string("settings.about.clientIdentity", ClientIdentity(clientIdentity()).machineString))
                .font(.caption)
                .foregroundStyle(.tertiary)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 260)
    }
}
