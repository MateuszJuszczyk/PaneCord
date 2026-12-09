import AppKit
import SwiftUI

/// Settings → Plugins: built-in and installed plugins, their switches and settings.
struct PluginsPane: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var host: PluginHost { PluginHost.shared }

    var body: some View {
        Form {
            Section {
                ForEach(host.entries) { entry in
                    PluginRow(entry: entry)
                }
            } header: {
                Text(LocalizedString.string("settings.plugins.section"))
            } footer: {
                Text(LocalizedString.string("settings.plugins.footer"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                HStack {
                    Button(LocalizedString.string("settings.plugins.openFolder")) {
                        if let folder = host.ensureDirectory() { NSWorkspace.shared.open(folder) }
                    }
                    .disabled(host.pluginsDirectory == nil)
                    Button(LocalizedString.string("settings.plugins.reload")) { host.reload() }
                    Spacer()
                }
                if let folder = host.pluginsDirectory {
                    Text(folder.path(percentEncoded: false))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
        // Rows appear and disappear when the folder is reloaded; a short fade keeps the list calm.
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: host.entries.map(\.id))
    }
}

private struct PluginRow: View {
    let entry: PluginHost.Entry
    @State private var showsSettings = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var host: PluginHost { PluginHost.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let manifest = entry.manifest {
                Toggle(isOn: enabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(manifest.name).font(.headline)
                            if !manifest.version.isEmpty {
                                Text(manifest.version).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(LocalizedString.string(manifest.isBuiltIn ? "settings.plugins.builtIn" : "settings.plugins.installed"))
                                .font(.caption2)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Capsule().fill(.quaternary))
                        }
                        if !manifest.summary.isEmpty {
                            Text(manifest.summary).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if !manifest.author.isEmpty {
                            Text(LocalizedString.string("settings.plugins.author", manifest.author))
                                .font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                }
                .toggleStyle(.switch)
                if let error = entry.error { errorLabel(error).transition(.opacity.combined(with: .move(edge: .top))) }
                if !manifest.settings.isEmpty {
                    DisclosureGroup(LocalizedString.string("settings.plugins.settings"), isExpanded: $showsSettings) {
                        PluginSettingsForm(pluginID: entry.id, settings: manifest.settings)
                            .padding(.top, 4)
                            .transition(.opacity)
                    }
                }
            } else {
                Text(entry.folder?.lastPathComponent ?? entry.id).font(.headline)
                errorLabel(entry.error ?? "")
            }
        }
        .padding(.vertical, 4)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: entry.error)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: showsSettings)
    }

    private var enabled: Binding<Bool> {
        Binding {
            host.isEnabled(entry.id)
        } set: { value in
            if value { Task { await host.requestEnable(entry.id) } } else { host.setEnabled(entry.id, false) }
        }
    }

    private func errorLabel(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}

/// A form generated from a plugin's settings schema.
private struct PluginSettingsForm: View {
    let pluginID: String
    let settings: [PluginSetting]
    private var host: PluginHost { PluginHost.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Reading the revision re-renders the form after any write, including one a
            // confirmation's "Don't ask again" made.
            let _ = host.settingsRevision
            ForEach(settings) { setting in
                field(setting)
                if !setting.detail.isEmpty {
                    Text(setting.detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Button(LocalizedString.string("settings.plugins.resetSettings")) { host.resetSettings(pluginID: pluginID) }
                .controlSize(.small)
        }
    }

    private func value(_ setting: PluginSetting) -> PluginValue {
        host.settingValue(pluginID: pluginID, key: setting.key) ?? setting.defaultValue
    }

    private func write(_ setting: PluginSetting, _ value: PluginValue) {
        host.setSetting(pluginID: pluginID, key: setting.key, value: value)
    }

    @ViewBuilder private func field(_ setting: PluginSetting) -> some View {
        switch setting.kind {
        case .bool:
            Toggle(setting.title, isOn: Binding { value(setting).boolValue ?? false } set: { write(setting, .bool($0)) })
        case .int(let range):
            Stepper(value: Binding { value(setting).intValue ?? range.lowerBound } set: { write(setting, .int($0)) }, in: range) {
                LabeledContent(setting.title) { Text("\(value(setting).intValue ?? range.lowerBound)").monospacedDigit() }
            }
        case .choice(let options):
            Picker(setting.title, selection: Binding { value(setting) } set: { write(setting, $0) }) {
                ForEach(options, id: \.value) { option in Text(option.label).tag(option.value) }
            }
        case .string:
            PluginTextField(title: setting.title, value: value(setting).stringValue ?? "") { write(setting, .string($0)) }
        }
    }
}

/// A text setting saved when editing ends, not on every keystroke.
private struct PluginTextField: View {
    let title: String
    let value: String
    let commit: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: $draft)
            .focused($focused)
            .onSubmit { commit(draft) }
            .onChange(of: focused) { _, isFocused in if !isFocused { commit(draft) } }
            .onAppear { draft = value }
            .onChange(of: value) { _, newValue in if !focused { draft = newValue } }
    }
}
