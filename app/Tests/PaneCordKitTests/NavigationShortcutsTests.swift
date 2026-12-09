import AppKit
import Carbon
import SwiftUI
import Testing
@testable import PaneCordKit

@MainActor @Suite struct NavigationShortcutsTests {
    @Test func existingDefaultsAppearInTheMenuAndHelp() throws {
        let defaults = try makeDefaults()
        let shortcuts = NavigationShortcuts(defaults: defaults)
        let expected: [(NavigationCommand, KeyEquivalent, SwiftUI.EventModifiers, String)] = [
            (.back, "[", .command, "⌘ ["),
            (.forward, "]", .command, "⌘ ]"),
            (.quickSwitcher, "k", .command, "⌘ K"),
            (.searchMessages, "f", .command, "⌘ F"),
            (.memberList, "m", [.shift, .command], "⇧ ⌘ M"),
            (.markServerRead, .escape, .shift, "⇧ ⎋"),
            (.showShortcuts, "/", .command, "⌘ /"),
        ]
        let menu = shortcuts.menuShortcuts
        #expect(menu.count == expected.count)
        for (command, key, flags, display) in expected {
            #expect(menu[command] == KeyboardShortcut(key, modifiers: flags))
            #expect(shortcuts[command].display == display)
        }
    }

    @Test func anEditUpdatesBothSurfacesAndRestoresAcrossReloads() throws {
        let defaults = try makeDefaults()
        defer { defaults.removeObject(forKey: NavigationShortcuts.defaultsKey) }
        let shortcuts = NavigationShortcuts(defaults: defaults)
        let custom = NavigationChord("j", modifiers: [.control, .command, .shift])

        try shortcuts.assign(custom, to: .showShortcuts)
        #expect(shortcuts.menuShortcuts[.showShortcuts] ==
                KeyboardShortcut("j", modifiers: [.control, .command, .shift], localization: .custom))
        #expect(shortcuts[.showShortcuts].display == "⌃ ⇧ ⌘ J")
        #expect(NavigationShortcuts(defaults: defaults)[.showShortcuts] == custom)

        try shortcuts.assign(NavigationCommand.showShortcuts.defaultChord, to: .showShortcuts)
        #expect(!shortcuts.hasOverrides)
        #expect(defaults.object(forKey: NavigationShortcuts.defaultsKey) == nil)
    }

    @Test func duplicatesAreRejectedAndRestoringDefaultsKeepsBindingsUnique() throws {
        let defaults = try makeDefaults()
        defer { defaults.removeObject(forKey: NavigationShortcuts.defaultsKey) }
        let shortcuts = NavigationShortcuts(defaults: defaults)
        let quickSwitcher = NavigationCommand.quickSwitcher.defaultChord
        let memberList = NavigationCommand.memberList.defaultChord
        #expect(throws: NavigationShortcutError.duplicate(.quickSwitcher)) {
            try shortcuts.assign(quickSwitcher, to: .showShortcuts)
        }
        #expect(!shortcuts.hasOverrides)

        try shortcuts.assign(NavigationChord("j", modifiers: .command), to: .memberList)
        try shortcuts.assign(memberList, to: .showShortcuts)
        #expect(NavigationShortcuts(defaults: defaults)[.showShortcuts] == memberList)
        #expect(throws: NavigationShortcutError.duplicate(.showShortcuts)) {
            try shortcuts.assign(memberList, to: .memberList)
        }

        shortcuts.resetAll()
        for command in NavigationCommand.allCases {
            #expect(shortcuts[command] == command.defaultChord)
        }
        #expect(defaults.object(forKey: NavigationShortcuts.defaultsKey) == nil)
    }

    @Test(arguments: [
        (NavigationChord("a", modifiers: []), NavigationShortcutError.requiresCommand),
        (NavigationChord("a", modifiers: [.option, .shift]), .requiresCommand),
        (NavigationChord("c", modifiers: .command), .reserved),
        (NavigationChord("v", modifiers: [.command, .option, .shift]), .reserved),
        (NavigationChord("q", modifiers: [.control, .command]), .reserved),
        (NavigationChord("s", modifiers: [.control, .command]), .reserved),
        (NavigationChord("/", modifiers: .control), .requiresCommand),
        (NavigationChord(.space, modifiers: .command), .unsupportedKey),
        (NavigationChord(.leftArrow, modifiers: .command), .unsupportedKey),
        (NavigationChord(.escape, modifiers: [.command, .option]), .unsupportedKey),
    ])
    func protectsTextAndSystemShortcuts(chord: NavigationChord, error: NavigationShortcutError) throws {
        let shortcuts = NavigationShortcuts(defaults: try makeDefaults())
        #expect(throws: error) { try shortcuts.assign(chord, to: .showShortcuts) }
        #expect(!shortcuts.hasOverrides)
    }

    @Test func commandFStaysReservedAfterRemappingSearch() throws {
        let defaults = try makeDefaults()
        defer { defaults.removeObject(forKey: NavigationShortcuts.defaultsKey) }
        let shortcuts = NavigationShortcuts(defaults: defaults)
        try shortcuts.assign(NavigationChord("j", modifiers: .command), to: .searchMessages)
        #expect(throws: NavigationShortcutError.reserved) {
            try shortcuts.assign(NavigationChord("f", modifiers: .command), to: .markServerRead)
        }
    }

    @Test func escapeCanBeRecordedWithShiftForMarkingTheServerRead() throws {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
                                                 modifierFlags: .shift, timestamp: 0, windowNumber: 0,
                                                 context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
                                                 isARepeat: false, keyCode: UInt16(kVK_Escape)))
        #expect(NavigationChord(event: event) == NavigationCommand.markServerRead.defaultChord)
    }

    @Test func invalidSavedEntriesFallBackAndUnrelatedBindingsSurvive() throws {
        let defaults = try makeDefaults()
        defer { defaults.removeObject(forKey: NavigationShortcuts.defaultsKey) }
        let valid = NavigationChord("j", modifiers: .command)
        let saved = [
            NavigationCommand.memberList.rawValue: NavigationChord("c", modifiers: .command),
            NavigationCommand.showShortcuts.rawValue: NavigationCommand.memberList.defaultChord,
            NavigationCommand.markServerRead.rawValue: valid,
            "unknownCommand": NavigationChord("l", modifiers: .command),
        ]
        defaults.set(try JSONEncoder().encode(saved), forKey: NavigationShortcuts.defaultsKey)
        let shortcuts = NavigationShortcuts(defaults: defaults)
        #expect(shortcuts[.memberList] == NavigationCommand.memberList.defaultChord)
        #expect(shortcuts[.showShortcuts] == NavigationCommand.showShortcuts.defaultChord)
        #expect(shortcuts[.markServerRead] == valid)
    }

    @Test(arguments: ["en", "pl", "de"])
    func settingsAndHelpLabelsAreLocalized(language: String) {
        let keys = [
            "settings.tab.shortcuts", "shortcuts.help", "app.menu.back", "app.menu.forward",
            "settings.shortcuts.section", "settings.shortcuts.recording", "settings.shortcuts.change",
            "settings.shortcuts.reset", "settings.shortcuts.resetAction", "settings.shortcuts.resetAll",
            "settings.shortcuts.unsupported", "settings.shortcuts.requiresCommand", "settings.shortcuts.reserved",
            "settings.shortcuts.conflict",
        ]
        for key in keys {
            #expect(LocalizedString.string(key, language: language) != key)
        }
    }

    private func makeDefaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "PaneCord.NavigationShortcutsTests.\(UUID().uuidString)"))
    }
}
