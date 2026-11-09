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
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup("PaneCord") {
            RootView().environment(model)
                .onAppear { model.applyAppearanceMode() }
        }
        .defaultSize(width: 1320, height: 820)
        .windowToolbarStyle(.unified)
        .commands {
            CommandMenu("Go") {
                Button("Quick Switcher…") { model.isQuickSwitcherPresented = true }
                    .keyboardShortcut("k", modifiers: .command)
                Button(model.isMemberListVisible ? "Hide Member List" : "Show Member List") { model.isMemberListVisible.toggle() }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                Divider()
                Button("Direct Messages") { Task { await model.select(scope: .home) } }
                    .keyboardShortcut("1", modifiers: [.command, .option])
            }
        }

        Settings {
            SettingsView().environment(model)
        }
    }
}
