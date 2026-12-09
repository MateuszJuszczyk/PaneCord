import SwiftUI

/// Settings that most people never need: how PaneCord reaches the network.
struct AdvancedPane: View {
    var body: some View {
        Form {
            ProxySection()
        }
        .formStyle(.grouped)
    }
}

/// The proxy for HTTP and the gateway. Nothing changes until Apply, which saves the settings
/// and reconnects through them.
private struct ProxySection: View {
    @Environment(\.accountSession) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settings = ProxySettings()
    @State private var saved = ProxySettings()
    @State private var failure: String?
    private let store = ProxySettingsStore.system

    var body: some View {
        Section(LocalizedString.string("proxy.section")) {
            Picker(LocalizedString.string("proxy.mode"), selection: $settings.mode) {
                Text(LocalizedString.string("proxy.mode.system")).tag(ProxySettings.Mode.system)
                Text(verbatim: "HTTP").tag(ProxySettings.Mode.http)
                Text(verbatim: "SOCKS5").tag(ProxySettings.Mode.socks5)
            }
            if settings.mode != .system {
                TextField(LocalizedString.string("proxy.host"), text: $settings.host, prompt: Text(verbatim: "proxy.example.com"))
                    .autocorrectionDisabled()
                TextField(LocalizedString.string("proxy.port"), text: $settings.port,
                          prompt: Text(verbatim: settings.mode == .http ? "8080" : "1080"))
                TextField(LocalizedString.string("proxy.username"), text: $settings.username)
                    .autocorrectionDisabled()
                SecureField(LocalizedString.string("proxy.password"), text: $settings.password)
                    .disabled(settings.username.isEmpty)
            }
            LabeledContent {
                Button(LocalizedString.string("proxy.apply")) { apply() }
                    .disabled(!settings.isComplete || settings == saved)
            } label: {
                Text(LocalizedString.string(settings.mode == .system ? "proxy.detail.system" : "proxy.detail.custom"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.red)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: settings.mode)
        .onAppear {
            settings = store.load()
            saved = settings
        }
    }

    private func apply() {
        do {
            try store.save(settings)
            saved = settings
            failure = nil
            // Signed out, there is nothing to reconnect: the next connection picks it up.
            if let session { session.applyProxyChange() } else { store.activate() }
        } catch {
            failure = LocalizedString.string("proxy.saveFailed")
        }
    }
}
