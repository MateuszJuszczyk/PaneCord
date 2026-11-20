import AppKit
import PaneCordKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct PaneCordApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var session = AppSession()
    /// Demo/screenshot mode: `-PaneCordMock YES` or `PANECORD_MOCK=1` runs the UI on
    /// `MockDiscordClient` and never touches the Keychain session or the network.
    @State private var mockModel: AppModel? = {
        let enabled = UserDefaults.standard.bool(forKey: "PaneCordMock") || ProcessInfo.processInfo.environment["PANECORD_MOCK"] == "1"
        return enabled ? AppModel(service: MockDiscordClient(), persistsAppearance: false) : nil
    }()
    private var activeModel: AppModel? { mockModel ?? session.model }
    /// The interface language. Every string is resolved while a body is evaluated, so a
    /// switch has to rebuild the tree rather than wait for the next redraw.
    @State private var localization = LocalizationStore.shared
    var body: some Scene {
        WindowGroup("PaneCord") {
            Group {
                if let model = activeModel {
                    RootView().environment(model)
                        .onAppear { model.applyAppearanceMode() }
                        .safeAreaInset(edge: .top, spacing: 0) {
                            if let status = session.connectionStatus ?? session.sessionWarning {
                                Text(status).font(.callout).frame(maxWidth: .infinity)
                                    .padding(8).background(.bar)
                            }
                        }
                } else if session.signInMethod == .password {
                    PasswordSignInView(
                        prompt: session.mfaPrompt,
                        status: session.status,
                        error: session.error,
                        isBusy: session.isBusy,
                        smsRequested: session.smsRequested,
                        onSubmit: { form in Task { await session.submitSignIn(form) } },
                        onSubmitCode: { form in Task { await session.submitMfaCode(form) } },
                        onRequestSms: { Task { await session.requestSmsCode() } },
                        onUseQr: { session.signIn() }
                    )
                } else {
                    LoginView(qrCode: session.qrCode, status: session.status, error: session.error, isBusy: session.isBusy, onRetry: {
                        session.retry()
                    }, onUsePassword: {
                        session.usePasswordSignIn()
                    })
                }
            }
            .task { if mockModel == nil { session.restore() } }
            .onOpenURL { url in
                guard let link = DeepLink.parse(url) else { return }
                Task { await activeModel?.open(link: link) }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                if mockModel == nil { session.stop() }
            }
            .id(localization.language)
        }
        .defaultSize(width: 1320, height: 820)
        .windowToolbarStyle(.unified)
        .commands {
            CommandMenu(LocalizedString.string("app.menu.account")) {
                Button(LocalizedString.string("app.menu.signOut")) { session.signOut() }
                    .disabled(session.model == nil || mockModel != nil)
            }
            CommandMenu(LocalizedString.string("app.menu.go")) {
                Button(LocalizedString.string("app.menu.quickSwitcher")) { activeModel?.isQuickSwitcherPresented = true }
                    .keyboardShortcut("k", modifiers: .command).disabled(activeModel == nil)
                Button(LocalizedString.string("app.menu.searchMessages")) { activeModel?.search.requestFocus() }
                    .keyboardShortcut("f", modifiers: .command).disabled(activeModel == nil)
                Button(LocalizedString.string("app.menu.memberList")) { activeModel?.isMemberListVisible.toggle() }
                    .keyboardShortcut("m", modifiers: [.command, .shift]).disabled(activeModel == nil)
            }
        }
        Settings {
            if let model = activeModel {
                SettingsView().environment(model).id(localization.language)
            } else {
                Text(LocalizedString.string("app.settings.signInRequired")).padding(32)
            }
        }
    }
}
