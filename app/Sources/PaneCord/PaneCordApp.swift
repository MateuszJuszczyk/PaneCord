import AppKit
import AVFoundation
import PaneCordKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var onTerminate: (@MainActor () async -> Void)?
    private var isTerminating = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        if Bundle.main.object(forInfoDictionaryKey: "CFBundleIconName") == nil,
           let icon = AppIcon.dockImage() {
            NSApp.applicationIconImage = icon
        }
        NSApp.activate()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isTerminating, let onTerminate = Self.onTerminate else { return .terminateNow }
        isTerminating = true
        Task { @MainActor in
            await onTerminate()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !MenuBarItem.isEnabled() }
}

@main
enum PaneCordMain {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().first == "--check-media-inputs" {
            // Never enable capture via a URL, a background launch or a pipe.
            guard isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1 else { exit(EXIT_FAILURE) }
            print("Test the microphone and camera briefly on this Mac? No files or network. Type TEST to start.")
            guard readLine() == "TEST" else { exit(EXIT_FAILURE) }
            NSApplication.shared.setActivationPolicy(.prohibited)
            Task { @MainActor in
                let passed = await LocalMediaCheck.run()
                exit(passed ? EXIT_SUCCESS : EXIT_FAILURE)
            }
            NSApplication.shared.run()
            return
        }
        if CommandLine.arguments.dropFirst().first == "--check-bundle" {
            // Validate the installed app on a machine without an account, network
            // or capture devices. Do not initialize a session or activate a window.
            NSApplication.shared.setActivationPolicy(.prohibited)
            if CommandLine.arguments.contains("--require-media-access") {
                // Query the system grants for this exact build. A check must never
                // prompt, start capture, or read the names of connected devices.
                var missing = false
                for (kind, name) in [(AVMediaType.audio, "microphone"), (.video, "camera")] {
                    let status = AVCaptureDevice.authorizationStatus(for: kind)
                    if status != .authorized {
                        let detail = status == .notDetermined ? "undecided" : "unavailable"
                        FileHandle.standardError.write(Data("PaneCord: \(name) access \(detail)\n".utf8))
                        missing = true
                    }
                }
                if missing { exit(EXIT_FAILURE) }
            }
            guard let png = SignInNotice.bundlePreview() else { exit(EXIT_FAILURE) }
            FileHandle.standardOutput.write(png)
            return
        }
        PaneCordApp.main()
    }
}

struct PaneCordApp: App {
    @FocusedValue(AppModel.self) private var focusedModel
    @Environment(\.openWindow) private var openWindow
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var session: AppSession
    @State private var shortcuts: NavigationShortcuts
    @AppStorage(MenuBarItem.key) private var showsMenuBarItem = false
    /// Demo/screenshot mode: `-PaneCordMock YES` or `PANECORD_MOCK=1` runs the UI on
    /// `MockDiscordClient` and never touches the Keychain session or the account.
    @State private var mockModel: AppModel?
    private var activeModel: AppModel? { mockModel ?? session.model }
    /// The interface language. Every string is resolved while a body is evaluated, so a
    /// switch has to rebuild the tree rather than wait for the next redraw.
    @State private var localization = LocalizationStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init() {
        // Before macOS builds its menus.
        LocalizationStore.shared.nameSystemMenus()
        let enabled = UserDefaults.standard.bool(forKey: "PaneCordMock") || ProcessInfo.processInfo.environment["PANECORD_MOCK"] == "1"
        let mock = enabled ? AppModel(service: MockDiscordClient(), persistsAppearance: false) : nil
        let session = AppSession(requireSignInNotice: mock == nil)
        if mock == nil {
            // Overlap Keychain read and Rust SQLite cache hydration with initial window creation.
            session.restore()
        }
        // Not tied to the window: with the menu bar item on, the app can quit without one.
        if mock == nil {
            AppDelegate.onTerminate = { await session.stopAndAwaitShutdown() }
            NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { session.stop() }
            }
            // The presented profile reports window focus per request. NSApp does not exist
            // yet inside App.init (SwiftUI creates it afterwards), so the initial report
            // is deferred to the main queue; the observers below cover later transitions.
            DispatchQueue.main.async { setClientFocused(NSApp.isActive) }
            NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                setClientFocused(true)
            }
            NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
                setClientFocused(false)
            }
        }
        _session = State(initialValue: session)
        _mockModel = State(initialValue: mock)
        let shortcuts = NavigationShortcuts()
        _shortcuts = State(initialValue: shortcuts)
        SettingsWindow.shared.configure {
            SettingsRoot(session: session, mockModel: mock, shortcuts: shortcuts)
        }
        // Installed plugins load from RootView's launch task, off the main actor and after
        // the window is up; the built-ins are registered on first use.
        LaunchWarmup.start()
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
        WindowGroup("PaneCord", id: MenuBarItem.mainWindow) {
            MainWindowRoot(session: session, mockModel: mockModel, language: localization.language)
                .environment(shortcuts)
                .onAppear {
                    guard mockModel == nil else { return }
                    session.installNotificationFallback { [openWindow] in MenuBarItem.showMainWindow(openWindow) }
                }
        }
        .defaultSize(width: 1320, height: 820)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .newItem) {
                Button(LocalizedString.string("app.menu.newWindow")) {
                    openWindow(id: MenuBarItem.mainWindow)
                }
                .keyboardShortcut("n", modifiers: .command)
            }
            CommandGroup(replacing: .appSettings) {
                Button(LocalizedString.string("sidebar.panel.settings") + "…") { SettingsWindow.shared.show() }
                    .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(after: .appInfo) {
                Button(LocalizedString.string("updates.menu")) {
                    // The result is a sheet on the main window, which may be closed.
                    MenuBarItem.showMainWindow(openWindow)
                    Task { await UpdateChecker.shared.checkNow() }
                }
            }
            CommandGroup(after: .help) {
                Button(LocalizedString.string("report.title")) { openWindow(id: "report-problem") }
                Button(NavigationCommand.showShortcuts.title) { openWindow(id: "keyboard-shortcuts") }
                    .keyboardShortcut(menuShortcuts[.showShortcuts])
            }
            CommandMenu(LocalizedString.string("app.menu.account")) {
                Button(LocalizedString.string("app.menu.signOut")) { session.signOut() }
                    .disabled(session.model == nil || mockModel != nil)
                Divider()
                ForEach(session.savedAccounts.filter { !session.requiresSignInNotice && $0.id != session.activeAccountID }) { account in
                    Button(LocalizedString.string("accounts.switchTo", account.title)) { session.switchAccount(to: account.id) }
                        .disabled(mockModel != nil)
                }
                Button(LocalizedString.string("accounts.addMenu")) { session.beginAddingAccount() }
                    .disabled(session.model == nil || mockModel != nil || !session.canAddAccount)
                Button(LocalizedString.string("connection.reconnectNow")) { session.reconnectNow() }
                    .disabled(session.model == nil || mockModel != nil)
            }
            CommandMenu(LocalizedString.string("app.menu.format")) {
                ForEach(ComposerFormatStyle.allCases) { style in
                    Button(LocalizedString.string(style.titleKey), systemImage: style.symbol) { focusedModel?.requestComposerFormat(style) }
                        .keyboardShortcut(Self.formatShortcut(style))
                        .disabled(focusedModel?.selectedChannelID == nil)
                }
            }
            SidebarCommands()
            CommandGroup(after: .sidebar) {
                Toggle(NavigationCommand.memberList.title, isOn: Binding(
                    get: { focusedModel?.isMemberListShown ?? false },
                    set: { _ in focusedModel?.toggleMemberList() }
                ))
                .keyboardShortcut(menuShortcuts[.memberList])
                .disabled(focusedModel == nil || focusedModel?.showingFriends == true || focusedModel?.showingPulse == true)
            }
            CommandMenu(LocalizedString.string("app.menu.voice")) {
                Button(NavigationCommand.toggleMute.title) { activeModel?.toggleMute() }
                    .keyboardShortcut(menuShortcuts[.toggleMute]).disabled(activeModel?.canToggleVoiceMute != true)
                Button(NavigationCommand.toggleDeafen.title) { activeModel?.toggleDeafen() }
                    .keyboardShortcut(menuShortcuts[.toggleDeafen]).disabled(activeModel?.isInVoice != true)
                Button(NavigationCommand.disconnectVoice.title) { activeModel?.disconnectVoice() }
                    .keyboardShortcut(menuShortcuts[.disconnectVoice]).disabled(activeModel?.isInVoice != true)
            }
            CommandMenu(LocalizedString.string("app.menu.go")) {
                Button(NavigationCommand.back.title) { Task { [focusedModel] in await focusedModel?.goBack() } }
                    .keyboardShortcut(menuShortcuts[.back])
                    .disabled(focusedModel?.canNavigateBack != true)
                Button(NavigationCommand.forward.title) { Task { [focusedModel] in await focusedModel?.goForward() } }
                    .keyboardShortcut(menuShortcuts[.forward])
                    .disabled(focusedModel?.channelHistory.canGoForward != true)
                Divider()
                Button(NavigationCommand.quickSwitcher.title) { focusedModel?.isQuickSwitcherPresented = true }
                    .keyboardShortcut(menuShortcuts[.quickSwitcher]).disabled(focusedModel == nil)
                Button(NavigationCommand.searchMessages.title) { focusedModel?.search.requestFocus() }
                    .keyboardShortcut(menuShortcuts[.searchMessages]).disabled(focusedModel == nil)
                Divider()
                Button(NavigationCommand.directMessages.title) { Task { [focusedModel] in await focusedModel?.selectFriends() } }
                    .keyboardShortcut(menuShortcuts[.directMessages]).disabled(focusedModel == nil)
                Button(NavigationCommand.mentionInbox.title) { focusedModel?.requestedPopover = .mentionInbox }
                    .keyboardShortcut(menuShortcuts[.mentionInbox]).disabled(focusedModel == nil)
                Button(NavigationCommand.pinnedMessages.title) { focusedModel?.requestedPopover = .pinnedMessages }
                    .keyboardShortcut(menuShortcuts[.pinnedMessages]).disabled(focusedModel?.canShowPins != true)
                Button(NavigationCommand.threads.title) { focusedModel?.requestedPopover = .threads }
                    .keyboardShortcut(menuShortcuts[.threads]).disabled(focusedModel?.canShowThreads != true)
                if let model = focusedModel, case .guild(let guild) = model.scope {
                    Divider()
                    Button(NavigationCommand.markServerRead.title) {
                        Task { await model.markScopeRead(in: .guild(guild)) }
                    }
                    .keyboardShortcut(menuShortcuts[.markServerRead])
                    .disabled(!model.canMarkScopeRead || model.scopeReadTargets.isEmpty)
                }
            }
        }
        MenuBarExtra(isInserted: $showsMenuBarItem) {
            MenuBarMenu(model: activeModel).interfaceLanguage(localization.language)
        } label: {
            MenuBarLabel(model: activeModel).id(localization.language)
        }
        Window(LocalizedString.string("downloads.title"), id: DownloadsView.windowID) {
            DownloadsView().interfaceLanguage(localization.language)
        }
        .defaultSize(width: 420, height: 460)
        .keyboardShortcut("l", modifiers: [.command, .option])
        .defaultLaunchBehavior(.suppressed)
        Window(LocalizedString.string("report.title"), id: "report-problem") {
            ReportProblemView()
                .environment(\.accountSession, mockModel == nil ? session : nil)
                .interfaceLanguage(localization.language)
        }
        .defaultSize(width: 600, height: 420)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        Window(LocalizedString.string("shortcuts.title"), id: "keyboard-shortcuts") {
            KeyboardShortcutsView(shortcuts: shortcuts).interfaceLanguage(localization.language)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
    }
}

/// One main window's content. The first window shows the session's own model; a later
/// window (File → New Window) shows a secondary model over the same signed-in service,
/// so the two windows keep independent selections for the one account. A second
/// *account* in a second window would need a per-window session (its own gateway
/// connection and core client), which the architecture does not have yet.
private struct MainWindowRoot: View {
    let session: AppSession
    let mockModel: AppModel?
    let language: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var windowID = UUID()
    @State private var windowModel: AppModel?
    @State private var links = PendingWindowLink()
    @State private var resolvedPrimary: ObjectIdentifier?

    private var readyAccount: Snowflake? {
        guard let primaryModel, resolvedPrimary == ObjectIdentifier(primaryModel),
              let windowModel, !windowModel.isBootstrapping else { return nil }
        return windowModel.currentUser?.id
    }

    private var primaryModel: AppModel? { mockModel ?? session.model }

    private var webLoginAction: (() -> Void)? {
        #if DEBUG
        { session.presentWebLogin() }
        #else
        nil
        #endif
    }

    var body: some View {
        Group {
            if primaryModel != nil {
                if let windowModel, resolvedPrimary == primaryModel.map(ObjectIdentifier.init) {
                    RootView(connectionStatus: session.connectionStatus ?? session.sessionWarning,
                             onReconnect: mockModel == nil ? { session.reconnectNow() } : nil)
                        .environment(windowModel)
                        .focusedSceneValue(windowModel)
                        .id(ObjectIdentifier(windowModel))
                        .onAppear { windowModel.applyAppearanceMode() }
                        .transition(.opacity)
                }
            } else if session.requiresSignInNotice {
                SignInNotice(onContinue: session.acknowledgeSignInNotice)
            } else if let target = session.switchingTo {
                AccountSwitchingView(account: target, status: session.status).transition(.opacity)
            } else if session.isRestoring {
                SessionRestoringView(status: session.status).transition(.opacity)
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
                    onUseQr: { session.signIn() },
                    problem: session.signInProblem,
                    onWebLogin: webLoginAction
                )
                .safeAreaInset(edge: .bottom) { SignInAccountsBar(session: session) }
                .disabled(session.isAwaitingPermission)
                .transition(.opacity)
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
                }, onWebLogin: webLoginAction,
                   onUseSavedLogin: session.savedLoginNeedsPermission ? { session.useSavedLogin() } : nil,
                   isAwaitingPermission: session.isAwaitingPermission)
                .safeAreaInset(edge: .bottom) { SignInAccountsBar(session: session) }
                .disabled(session.isAwaitingPermission)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: SessionSurface(model: primaryModel != nil, switching: session.switchingTo?.id, restoring: session.isRestoring, password: session.signInMethod == .password))
        .environment(\.accountSession, mockModel == nil ? session : nil)
        .captchaSheet()
        #if DEBUG
        .webLoginSheet(session)
        #endif
        .updateSheet()
        .interfaceLanguage(language)
        .task { if mockModel == nil { session.restore() } }
        .task {
            // After the first screen has settled, so launch pays nothing for it.
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { SettingsWindow.shared.prepare() }
        }
        .task(id: primaryModel.map(ObjectIdentifier.init)) { resolveModel() }
        .onChange(of: readyAccount) { deliverLink() }
        .onOpenURL { url in
            guard let link = DeepLink.parse(url) else { return }
            links.receive(link, attempt: session.navigationAttempt,
                          account: session.switchingTo?.id ?? session.activeAccountID)
            deliverLink()
        }
        .onDisappear { WindowModelRegistry.shared.release(windowID) }
    }

    private func deliverLink() {
        let attempt = session.navigationAttempt
        guard let windowModel, let link = links.take(attempt: attempt, readyAccount: readyAccount) else { return }
        Task { @MainActor in
            guard attempt == session.navigationAttempt, self.windowModel === windowModel else { return }
            await windowModel.open(link: link)
        }
    }

    private func resolveModel() {
        guard let primaryModel else {
            windowModel = nil
            resolvedPrimary = nil
            return
        }
        windowModel = WindowModelRegistry.shared.model(for: windowID, primary: primaryModel)
        resolvedPrimary = ObjectIdentifier(primaryModel)
        deliverLink()
    }
}

/// Settings content, following the active session and the interface language.
private struct SettingsRoot: View {
    let session: AppSession
    let mockModel: AppModel?
    let shortcuts: NavigationShortcuts
    @State private var localization = LocalizationStore.shared

    var body: some View {
        SettingsView.root(model: mockModel ?? session.model, shortcuts: shortcuts)
            .environment(\.accountSession, mockModel == nil ? session : nil)
            .interfaceLanguage(localization.language)
    }
}

/// Which top-level surface the window shows, so a change between them can animate.
private struct SessionSurface: Equatable {
    let model: Bool
    let switching: Snowflake?
    let restoring: Bool
    let password: Bool
}

