import SwiftUI

public struct SettingsView: View {
    public init() {}
    public var body: some View {
        TabView {
            Tab("My Account", systemImage: "person.crop.circle") { MyAccountPane() }
            Tab("Appearance", systemImage: "paintpalette") { AppearancePane() }
            Tab("Notifications", systemImage: "bell") { NotificationsPane() }
            Tab("Voice & Video", systemImage: "waveform") { VoiceVideoPane() }
            Tab("About", systemImage: "info.circle") { AboutPane() }
        }
        .frame(width: 560)
    }
}

private struct NotificationsPane: View {
    @AppStorage("PaneCordDesktopNotifications") private var enabled = true

    var body: some View {
        Form {
            Section("Desktop notifications") {
                Toggle("Show notifications for mentions and direct messages", isOn: $enabled)
                Text("Notifications are suppressed for the channel you are currently reading while PaneCord is active. Permission is requested from macOS on first launch.")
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
            Section("Appearance") {
                Picker("Appearance", selection: $model.appearance.mode) {
                    ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Accent color", selection: $model.appearance.accent) {
                    ForEach(AccentChoice.allCases) { Text($0.title).tag($0) }
                }
                Picker("Background", selection: $model.appearance.background) {
                    ForEach(BackgroundStyle.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text("Reduce Transparency and Increase Contrast take precedence over your background choice.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Layout") {
                Picker("Message density", selection: $model.appearance.density) {
                    ForEach(Density.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Section {
                Button("Reset to Defaults") { model.appearance = AppearanceSettings() }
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
            Text("A free, open-source, native macOS Discord client.\nGPL-3.0 · no telemetry").multilineTextAlignment(.center).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 260)
    }
}
