import AppKit
import Carbon
import Observation
import SwiftUI

struct NavigationShortcutsPane: View {
    let shortcuts: NavigationShortcuts
    @State private var recorder = NavigationShortcutRecorder()

    var body: some View {
        Form {
            Section(LocalizedString.string("settings.shortcuts.section")) {
                ForEach(NavigationCommand.allCases) { command in
                    LabeledContent(command.title) {
                        HStack {
                            Button {
                                if recorder.command == command {
                                    recorder.stop()
                                } else {
                                    recorder.start(command, shortcuts: shortcuts)
                                }
                            } label: {
                                if recorder.command == command {
                                    Text(LocalizedString.string("settings.shortcuts.recording"))
                                } else {
                                    Text(shortcuts[command].display)
                                        .font(.system(.body, design: .monospaced))
                                }
                            }
                            .accessibilityLabel(LocalizedString.string("settings.shortcuts.change", command.title))
                            .accessibilityValue(recorder.command == command
                                ? LocalizedString.string("settings.shortcuts.recording") : shortcuts[command].display)

                            Button(LocalizedString.string("settings.shortcuts.reset")) {
                                recorder.stop()
                                recorder.assign(command.defaultChord, to: command, shortcuts: shortcuts)
                            }
                            .accessibilityLabel(LocalizedString.string("settings.shortcuts.resetAction", command.title))
                            .disabled(shortcuts[command] == command.defaultChord)
                        }
                    }
                    if let feedback = recorder.feedback, feedback.command == command {
                        Text(feedback.error.message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                Button(LocalizedString.string("settings.shortcuts.resetAll")) {
                    recorder.stop()
                    recorder.feedback = nil
                    shortcuts.resetAll()
                }
                .disabled(!shortcuts.hasOverrides)
            }
        }
        .formStyle(.grouped)
        .frame(height: 390)
        .onDisappear { recorder.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
            if let window = recorder.window, notification.object as? NSWindow === window {
                recorder.stop()
            }
        }
    }
}

@MainActor @Observable
private final class NavigationShortcutRecorder {
    private(set) var command: NavigationCommand?
    var feedback: (command: NavigationCommand, error: NavigationShortcutError)?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private(set) weak var window: NSWindow?

    func start(_ command: NavigationCommand, shortcuts: NavigationShortcuts) {
        stop()
        feedback = nil
        guard let window = NSApp.keyWindow else { return }
        self.window = window
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak window] event in
            guard let self, let window, window.isKeyWindow,
                  event.window == nil || event.window === window else { return event }
            guard !event.isARepeat else { return nil }
            return self.capture(event, for: command, shortcuts: shortcuts)
        }
        if monitor != nil { self.command = command }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        window = nil
        command = nil
    }

    func assign(_ chord: NavigationChord, to command: NavigationCommand, shortcuts: NavigationShortcuts) {
        do {
            try shortcuts.assign(chord, to: command)
            feedback = nil
        } catch {
            feedback = (command, error)
        }
    }

    private func capture(_ event: NSEvent, for command: NavigationCommand, shortcuts: NavigationShortcuts) -> NSEvent? {
        stop()
        let flags = event.modifierFlags.intersection(NavigationChord.trackedModifiers)
        if event.keyCode == kVK_Escape, flags.isEmpty { return nil }
        if isSystemShortcut(event, flags: flags) {
            feedback = (command, .reserved)
            return event
        }
        if let chord = NavigationChord(event: event) {
            assign(chord, to: command, shortcuts: shortcuts)
        } else {
            feedback = (command, .unsupportedKey)
        }
        return nil
    }

    private func isSystemShortcut(_ event: NSEvent, flags: NSEvent.ModifierFlags) -> Bool {
        var hotKeys: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&hotKeys) == noErr,
              let entries = hotKeys?.takeRetainedValue() as? [[String: Any]] else { return false }
        // Carbon and AppKit report the same four modifiers in different bit positions.
        var modifiers = 0
        if flags.contains(.command) { modifiers |= cmdKey }
        if flags.contains(.shift) { modifiers |= shiftKey }
        if flags.contains(.option) { modifiers |= optionKey }
        if flags.contains(.control) { modifiers |= controlKey }
        return entries.contains {
            $0["kHISymbolicHotKeyEnabled"] as? Bool == true
                && $0["kHISymbolicHotKeyCode"] as? Int == Int(event.keyCode)
                && $0["kHISymbolicHotKeyModifiers"] as? Int == modifiers
        }
    }
}

private extension NavigationShortcutError {
    var message: String {
        switch self {
        case .unsupportedKey: LocalizedString.string("settings.shortcuts.unsupported")
        case .requiresCommand: LocalizedString.string("settings.shortcuts.requiresCommand")
        case .reserved: LocalizedString.string("settings.shortcuts.reserved")
        case .duplicate(let command): LocalizedString.string("settings.shortcuts.conflict", command.title)
        }
    }
}
