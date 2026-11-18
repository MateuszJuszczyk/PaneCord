import SwiftUI

/// Resolves catalog keys against the PaneCordKit resource bundle. SwiftUI's
/// `LocalizedStringKey` overloads look in the main bundle, which does not carry
/// this target's catalog, so every settings string goes through here instead.
enum LocalizedString {
    static let bundle = Bundle.module

    static func string(_ key: String) -> String {
        NSLocalizedString(key, bundle: bundle, comment: "")
    }

    /// For values assembled at runtime, such as a counter or a version line.
    static func string(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: string(key), arguments: arguments)
    }
}

public struct SettingsView: View {
    public init() {}
    public var body: some View {
        TabView {
            Tab(LocalizedString.string("settings.tab.account"), systemImage: "person.crop.circle") { MyAccountPane() }
            Tab(LocalizedString.string("settings.tab.appearance"), systemImage: "paintpalette") { AppearancePane() }
            Tab(LocalizedString.string("settings.tab.notifications"), systemImage: "bell") { NotificationsPane() }
            Tab(LocalizedString.string("settings.tab.voiceVideo"), systemImage: "waveform") { VoiceVideoPane() }
            Tab(LocalizedString.string("settings.tab.about"), systemImage: "info.circle") { AboutPane() }
        }
        .frame(width: 560)
    }
}

private struct NotificationsPane: View {
    @AppStorage("PaneCordDesktopNotifications") private var enabled = true

    var body: some View {
        Form {
            Section(LocalizedString.string("settings.notifications.section")) {
                Toggle(LocalizedString.string("settings.notifications.enable"), isOn: $enabled)
                Text(LocalizedString.string("settings.notifications.detail"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(height: 220)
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
        }
        .frame(maxWidth: .infinity)
        .frame(height: 260)
    }
}
