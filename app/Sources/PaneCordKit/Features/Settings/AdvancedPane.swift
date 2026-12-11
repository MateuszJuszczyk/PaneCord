import AppKit
import PaneCordCore
import SwiftUI

/// Settings that most people never need: the network, what is kept on disk, and the facts
/// a bug report asks for.
struct AdvancedPane: View {
    var body: some View {
        Form {
            ProxySection()
            StorageSection()
            DiagnosticsSection()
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
                    .onChange(of: settings.password) { _, value in
                        if !value.isEmpty { settings.passwordUnavailable = false }
                    }
            }
            LabeledContent {
                Button(LocalizedString.string("proxy.apply")) { apply() }
                    .disabled(!settings.isComplete || settings == saved)
            } label: {
                Text(LocalizedString.string(settings.mode == .system ? "proxy.detail.system" : "proxy.detail.custom"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if settings.passwordUnavailable {
                Label(LocalizedString.string("proxy.unavailable"), systemImage: "lock.trianglebadge.exclamationmark")
                    .font(.caption).foregroundStyle(.red)
                Button(LocalizedString.string("common.retry")) {
                    settings = store.load()
                    saved = settings
                    failure = nil
                }
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.red)
            }
        }
        .animation(reduceMotion ? nil : .paneStandard, value: settings.mode)
        .onAppear {
            settings = store.load()
            saved = settings
        }
    }

    private func apply() {
        do {
            try store.save(settings)
            failure = nil
        } catch {
            // Deleting an old secret can fail after the new route was committed.
            guard store.load() == settings else {
                failure = LocalizedString.string("proxy.saveFailed")
                return
            }
            failure = LocalizedString.string("proxy.cleanupFailed")
        }
        saved = settings
        if let session { session.applyProxyChange(settings) } else { NetworkProxy.current = settings.proxy }
    }
}

/// What the caches occupy, how large media may grow, and a way to empty them.
private struct StorageSection: View {
    @Environment(AppModel.self) private var model: AppModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(MediaCacheLimit.key) private var limit = MediaCacheLimit.standard.rawValue
    @State private var usage: StorageUsage?
    @State private var isClearing = false
    @State private var failed = false

    var body: some View {
        Section(LocalizedString.string("storage.section")) {
            size(LocalizedString.string("storage.media"), usage?.media)
            size(LocalizedString.string("storage.messages"), usage?.messages)
            Picker(LocalizedString.string("storage.limit"), selection: $limit) {
                ForEach(MediaCacheLimit.allCases) { Text(Self.format(Int64($0.bytes))).tag($0.rawValue) }
            }
            .onChange(of: limit) {
                MediaPipeline.shared.trimCache()
                Task { await measure() }
            }
            LabeledContent {
                Button(LocalizedString.string("storage.clear")) { Task { await clear() } }
                    .disabled(isClearing)
            } label: {
                Text(LocalizedString.string("storage.detail"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if failed {
                Label(LocalizedString.string("storage.clearFailed"), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.red)
            }
        }
        .task { await measure() }
    }

    private func size(_ title: String, _ bytes: Int64?) -> some View {
        LabeledContent(title) {
            Text(bytes.map(Self.format) ?? "—")
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(reduceMotion ? nil : .paneStandard, value: bytes)
        }
    }

    private static func format(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file))
    }

    private func measure() async {
        guard let root = StorageUsage.cacheRoot else { return }
        usage = await Task.detached(priority: .utility) { StorageUsage.measure(in: root) }.value
    }

    private func clear() async {
        isClearing = true
        failed = false
        defer { isClearing = false }
        await MediaPipeline.shared.clearCache()
        URLCache.shared.removeAllCachedResponses()
        if let root = StorageUsage.cacheRoot {
            for path in ["app.panecord.PaneCord/Media", "PaneCord/Sounds"] {
                try? FileManager.default.removeItem(at: root.appending(path: path))
            }
        }
        do { try await (model?.service as? any LocalCacheService)?.clearMessageCache() }
        catch { failed = true }
        await measure()
    }
}

private struct DiagnosticsSection: View {
    @Environment(\.accountSession) private var session
    @State private var preview = ""
    @State private var showingPreview = false
    @State private var preparing = false
    @State private var copied = false

    var body: some View {
        Section(LocalizedString.string("diagnostics.section")) {
            LabeledContent {
                Button(LocalizedString.string("members.widget.preview")) {
                    preparing = true
                    Task { await preparePreview() }
                }
                .disabled(preparing)
            } label: {
                Text(LocalizedString.string("diagnostics.detail"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $showingPreview, onDismiss: { preview = "" }) {
            VStack(alignment: .leading, spacing: 16) {
                Text(LocalizedString.string("diagnostics.section")).font(.headline)
                ScrollView {
                    Text(verbatim: preview).font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Button(LocalizedString.string("common.done")) { showingPreview = false }
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(LocalizedString.string(copied ? "diagnostics.copied" : "diagnostics.copy")) {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(preview, forType: .string)
                    }
                }
            }
            .padding(20).frame(minWidth: 480, idealWidth: 580, minHeight: 320)
        }
    }

    private func preparePreview() async {
        defer { preparing = false }
        let attempt = session?.navigationAttempt
        let usage: StorageUsage? = if let root = StorageUsage.cacheRoot {
            await Task.detached(priority: .utility) { StorageUsage.measure(in: root) }.value
        } else {
            nil
        }
        guard !Task.isCancelled, attempt == session?.navigationAttempt else { return }
        let report = Diagnostics(
            build: BuildInfo(bundle: .main).displayString,
            client: ClientIdentity(clientIdentity()).machineString,
            system: Diagnostics.systemDescription,
            language: LocalizationStore.shared.language ?? Locale.current.identifier,
            signedIn: session?.model != nil,
            gateway: session?.gatewayState ?? "demo",
            proxy: ProxySettingsStore.system.storedMode,
            usage: usage,
            activity: activityCounters()
        ).report
        preview = ([report] + (session?.takeDiagnosticEvents() ?? [])).joined(separator: "\n")
        copied = false
        showingPreview = true
    }
}
