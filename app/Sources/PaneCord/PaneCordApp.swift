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
    var body: some Scene {
        WindowGroup("PaneCord") {
            Group {
                if let model = session.model {
                    RootView().environment(model)
                        .onAppear { model.applyAppearanceMode() }
                        .safeAreaInset(edge: .top, spacing: 0) {
                            if let status = session.connectionStatus ?? session.sessionWarning {
                                Text(status).font(.callout).frame(maxWidth: .infinity)
                                    .padding(8).background(.bar)
                            }
                        }
                } else {
                    LoginView(qrCode: session.qrCode, status: session.status, error: session.error, isBusy: session.isBusy) {
                        session.retry()
                    }
                }
            }
            .task { session.restore() }
        }
        .defaultSize(width: 1320, height: 820)
        .windowToolbarStyle(.unified)
        .commands {
            CommandMenu("Konto") {
                Button("Wyloguj się") { session.signOut() }
                    .disabled(session.model == nil)
            }
            CommandMenu("Go") {
                Button("Quick Switcher…") { session.model?.isQuickSwitcherPresented = true }
                    .keyboardShortcut("k", modifiers: .command).disabled(session.model == nil)
                Button("Member List") { session.model?.isMemberListVisible.toggle() }
                    .keyboardShortcut("m", modifiers: [.command, .shift]).disabled(session.model == nil)
            }
        }
        Settings {
            if let model = session.model { SettingsView().environment(model) }
            else { Text("Zaloguj się, aby otworzyć ustawienia.").padding(32) }
        }
    }
}
