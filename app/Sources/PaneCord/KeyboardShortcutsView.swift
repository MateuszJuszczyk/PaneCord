import PaneCordKit
import SwiftUI

struct KeyboardShortcutsView: View {
    let shortcuts: NavigationShortcuts

    var body: some View {
        Form {
            Section(LocalizedString.string("settings.shortcuts.section")) {
                ForEach(NavigationCommand.allCases.filter { $0 != .showShortcuts && shortcuts[$0].isAssigned }) { command in
                    shortcut(command.title, shortcuts[command].display)
                }
                shortcut(LocalizedString.string("shortcuts.deleteSelected"), "⌫")
                shortcut(LocalizedString.string("shortcuts.messageActions"), "⇧ F10")
            }
            Section(LocalizedString.string("shortcuts.help")) {
                shortcut(NavigationCommand.showShortcuts.title, shortcuts[.showShortcuts].display)
            }
            Section(LocalizedString.string("shortcuts.composer")) {
                shortcut(LocalizedString.string("shortcuts.send"), "↩")
                shortcut(LocalizedString.string("shortcuts.newline"), "⇧ ↩")
                shortcut(LocalizedString.string("shortcuts.editLast"), "↑")
                shortcut(LocalizedString.string("shortcuts.acceptSuggestion"), "⇥")
                shortcut(LocalizedString.string("shortcuts.cancel"), "esc")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
        .translucentWindow(level: .content)
    }

    private func shortcut(_ label: String, _ keys: String) -> some View {
        LabeledContent(label) {
            Text(keys)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }
}
