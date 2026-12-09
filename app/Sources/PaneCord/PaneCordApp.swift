import AppKit
import PaneCordKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        if Bundle.main.object(forInfoDictionaryKey: "CFBundleIconName") == nil,
           let icon = AppIcon.image() {
            NSApp.applicationIconImage = icon
        }
        NSApp.activate()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct PaneCordApp: App {
    @Environment(\.openWindow) private var openWindow
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var session: AppSession
    @State private var shortcuts = NavigationShortcuts()
    /// Demo/screenshot mode: `-PaneCordMock YES` or `PANECORD_MOCK=1` runs the UI on
    /// `MockDiscordClient` and never touches the Keychain session or the account.
    @State private var mockModel: AppModel?
    private var activeModel: AppModel? { mockModel ?? session.model }
    /// The interface language. Every string is resolved while a body is evaluated, so a
    /// switch has to rebuild the tree rather than wait for the next redraw.
    @State private var localization = LocalizationStore.shared

    init() {
        let enabled = UserDefaults.standard.bool(forKey: "PaneCordMock") || ProcessInfo.processInfo.environment["PANECORD_MOCK"] == "1"
        let mock = enabled ? AppModel(service: MockDiscordClient(), persistsAppearance: false) : nil
        let session = AppSession()
        if mock == nil {
            // Overlap Keychain read and Rust SQLite cache hydration with initial window creation.
            session.restore()
        }
        _session = State(initialValue: session)
        _mockModel = State(initialValue: mock)
        // Installed plugins load at launch; the built-ins are registered on first use.
        PluginHost.shared.reload()
    }
    /// Fixed shortcuts for the composer's formatting commands, matching Discord's own.
    private static func formatShortcut(_ style: ComposerFormatStyle) -> KeyboardShortcut? {
        switch style {
        case .bold: KeyboardShortcut("b", modifiers: .command)
        case .italic: KeyboardShortcut("i", modifiers: .command)
        case .underline: KeyboardShortcut("u", modifiers: .command)
        case .strikethrough: KeyboardShortcut("x", modifiers: [.command, .shift])
        case .code: KeyboardShortcut("e", modifiers: .command)
        case .codeBlock: KeyboardShortcut("e", modifiers: [.command, .shift])
        case .spoiler, .quote: nil
        }
    }

    var body: some Scene {
        let menuShortcuts = shortcuts.menuShortcuts
        WindowGroup("PaneCord") {
            Group {
                if let model = activeModel {
                    RootView(connectionStatus: session.connectionStatus ?? session.sessionWarning)
                        .environment(model)
                        .onAppear { model.applyAppearanceMode() }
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
                    LoginView(qrCode: session.qrCode, status: session.status, error: session.error, isBusy: session.isBusy,
                              approvalUsername: session.approvalUsername, onRetry: {
                        if session.approvalUsername != nil {
                            session.signIn()
                        } else {
                            session.retry()
                        }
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
            CommandGroup(after: .help) {
                Button(NavigationCommand.showShortcuts.title) { openWindow(id: "keyboard-shortcuts") }
                    .keyboardShortcut(menuShortcuts[.showShortcuts])
            }
            CommandMenu(LocalizedString.string("app.menu.account")) {
                Button(LocalizedString.string("app.menu.signOut")) { session.signOut() }
                    .disabled(session.model == nil || mockModel != nil)
            }
            CommandMenu(LocalizedString.string("app.menu.format")) {
                ForEach(ComposerFormatStyle.allCases) { style in
                    Button(LocalizedString.string(style.titleKey), systemImage: style.symbol) { activeModel?.requestComposerFormat(style) }
                        .keyboardShortcut(Self.formatShortcut(style))
                        .disabled(activeModel?.selectedChannelID == nil)
                }
            }
            SidebarCommands()
            CommandGroup(after: .sidebar) {
                Toggle(NavigationCommand.memberList.title, isOn: Binding(
                    get: { activeModel?.isMemberListShown ?? false },
                    set: { _ in activeModel?.toggleMemberList() }
                ))
                .keyboardShortcut(menuShortcuts[.memberList])
                .disabled(activeModel == nil || activeModel?.showingFriends == true)
            }
            CommandMenu(LocalizedString.string("app.menu.go")) {
                Button(NavigationCommand.back.title) { Task { await activeModel?.goBack() } }
                    .keyboardShortcut(menuShortcuts[.back])
                    .disabled(activeModel?.channelHistory.canGoBack != true)
                Button(NavigationCommand.forward.title) { Task { await activeModel?.goForward() } }
                    .keyboardShortcut(menuShortcuts[.forward])
                    .disabled(activeModel?.channelHistory.canGoForward != true)
                Divider()
                Button(NavigationCommand.quickSwitcher.title) { activeModel?.isQuickSwitcherPresented = true }
                    .keyboardShortcut(menuShortcuts[.quickSwitcher]).disabled(activeModel == nil)
                Button(NavigationCommand.searchMessages.title) { activeModel?.search.requestFocus() }
                    .keyboardShortcut(menuShortcuts[.searchMessages]).disabled(activeModel == nil)
                if let model = activeModel, case .guild(let guild) = model.scope {
                    Divider()
                    Button(NavigationCommand.markServerRead.title) {
                        Task { await model.markScopeRead(in: .guild(guild)) }
                    }
                    .keyboardShortcut(menuShortcuts[.markServerRead])
                    .disabled(!model.canMarkScopeRead || model.scopeReadTargets.isEmpty)
                }
            }
        }
        Window(LocalizedString.string("shortcuts.title"), id: "keyboard-shortcuts") {
            KeyboardShortcutsView(shortcuts: shortcuts).id(localization.language)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        Settings {
            SettingsView(shortcuts: shortcuts).environment(activeModel).id(localization.language)
        }
    }
}
