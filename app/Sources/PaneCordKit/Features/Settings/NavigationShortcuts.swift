import AppKit
import Observation
import SwiftUI

public enum NavigationCommand: String, CaseIterable, Identifiable, Sendable {
    case back
    case forward
    case quickSwitcher
    case searchMessages
    case memberList
    case markServerRead
    case showShortcuts

    public var id: Self { self }

    public var title: String {
        switch self {
        case .back: LocalizedString.string("app.menu.back")
        case .forward: LocalizedString.string("app.menu.forward")
        case .quickSwitcher: LocalizedString.string("app.menu.quickSwitcher")
        case .searchMessages: LocalizedString.string("app.menu.searchMessages")
        case .memberList: LocalizedString.string("app.menu.memberList")
        case .markServerRead: LocalizedString.string("shortcuts.markServerRead")
        case .showShortcuts: LocalizedString.string("shortcuts.title")
        }
    }

    var defaultChord: NavigationChord {
        switch self {
        case .back: NavigationChord("[", modifiers: .command)
        case .forward: NavigationChord("]", modifiers: .command)
        case .quickSwitcher: NavigationChord("k", modifiers: .command)
        case .searchMessages: NavigationChord("f", modifiers: .command)
        case .memberList: NavigationChord("m", modifiers: [.command, .shift])
        case .markServerRead: NavigationChord(.escape, modifiers: .shift)
        case .showShortcuts: NavigationChord("/", modifiers: .command)
        }
    }
}

public struct NavigationChord: Codable, Hashable, Sendable {
    private let key: String
    private let modifierMask: UInt
    static let trackedModifiers: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

    init(_ key: KeyEquivalent, modifiers: NSEvent.ModifierFlags) {
        self.key = String(key.character)
        modifierMask = modifiers.rawValue
    }

    init?(event: NSEvent) {
        guard !event.modifierFlags.contains(.function) else { return nil }
        var modifiers = event.modifierFlags.intersection(Self.trackedModifiers)
        let layoutModifiers = modifiers.intersection([.command, .shift])
        guard let characters = event.characters(byApplyingModifiers: layoutModifiers) ?? event.charactersIgnoringModifiers,
              characters.count == 1, let character = characters.first else { return nil }
        let lowercase = characters.lowercased()
        guard lowercase.count == 1 else { return nil }
        // AppKit matches shifted punctuation by the resulting character, e.g. ":".
        // Shift stays explicit on letters and on keys whose character did not change.
        if modifiers.contains(.shift), !character.isLetter,
           let unshifted = event.characters(byApplyingModifiers: layoutModifiers.subtracting(.shift)),
           unshifted != characters {
            modifiers.remove(.shift)
        }
        self.init(KeyEquivalent(Character(lowercase)), modifiers: modifiers)
    }

    var modifiers: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifierMask) }

    public var display: String {
        var keys: [String] = []
        if modifiers.contains(.control) { keys.append("⌃") }
        if modifiers.contains(.option) { keys.append("⌥") }
        if modifiers.contains(.shift) { keys.append("⇧") }
        if modifiers.contains(.command) { keys.append("⌘") }
        let uppercase = key.uppercased()
        keys.append(key == String(KeyEquivalent.escape.character) ? "⎋" : (uppercase.count == 1 ? uppercase : key))
        return keys.joined(separator: " ")
    }

    func keyboardShortcut(localization: KeyboardShortcut.Localization) -> KeyboardShortcut {
        var flags: EventModifiers = []
        if modifiers.contains(.control) { flags.insert(.control) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.command) { flags.insert(.command) }
        return KeyboardShortcut(KeyEquivalent(Character(key)), modifiers: flags, localization: localization)
    }

    func validation(for command: NavigationCommand) -> NavigationShortcutError? {
        // Keep the existing bindings, including Shift-Escape for marking a server read.
        if self == command.defaultChord { return nil }
        guard modifiers.isSubset(of: Self.trackedModifiers),
              let character = key.first, key.count == 1, key == key.lowercased(),
              character.isLetter || character.isNumber || character.isPunctuation || character.isSymbol else {
            return .unsupportedKey
        }
        guard modifiers.contains(.command) else { return .requiresCommand }

        // System and standard text-editing equivalents, including absent stock menu
        // items, the sidebar toggle and the login view's QR retry shortcut.
        let reserved: String
        switch modifiers {
        case .command: reserved = "abcefghikmnopqrstuvwxz,.`~;:?{}|+-="
        case [.command, .shift]: reserved = "aghpqsvwz3456,.`~;:?{}|+-="
        case [.command, .option]: reserved = "cdfhimtvw`~"
        case [.command, .control]: reserved = "dfqs"
        case [.command, .option, .shift]: reserved = "qv3456"
        case [.command, .control, .shift], [.command, .control, .option, .shift]: reserved = "3456"
        case [.command, .control, .option]: reserved = "8,."
        default: reserved = ""
        }
        return reserved.contains(character) ? .reserved : nil
    }
}

enum NavigationShortcutError: Error, Equatable {
    case unsupportedKey
    case requiresCommand
    case reserved
    case duplicate(NavigationCommand)
}

@MainActor @Observable
public final class NavigationShortcuts {
    static let defaultsKey = "PaneCord.navigationShortcuts"
    private let defaults: UserDefaults
    private var overrides: [String: NavigationChord] = [:]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode([String: NavigationChord].self, from: data) {
            for command in NavigationCommand.allCases {
                if let chord = saved[command.rawValue], chord != command.defaultChord,
                   chord.validation(for: command) == nil {
                    overrides[command.rawValue] = chord
                }
            }
        }
        // A bad saved entry can fall back to a default that another override uses.
        // Remove the conflicting override while retaining unrelated preferences.
        while let command = NavigationCommand.allCases.first(where: { command in
            overrides[command.rawValue] != nil && conflict(for: self[command], except: command) != nil
        }) {
            overrides.removeValue(forKey: command.rawValue)
        }
    }

    public subscript(command: NavigationCommand) -> NavigationChord {
        overrides[command.rawValue] ?? command.defaultChord
    }

    public var menuShortcuts: [NavigationCommand: KeyboardShortcut] {
        Dictionary(uniqueKeysWithValues: NavigationCommand.allCases.map { command in
            let chord = self[command]
            let shortcut = chord.keyboardShortcut(localization: chord == command.defaultChord ? .automatic : .custom)
            return (command, shortcut)
        })
    }

    var hasOverrides: Bool { !overrides.isEmpty }

    func assign(_ chord: NavigationChord, to command: NavigationCommand) throws(NavigationShortcutError) {
        if let other = conflict(for: chord, except: command) { throw .duplicate(other) }
        if let error = chord.validation(for: command) { throw error }
        guard self[command] != chord else { return }
        overrides[command.rawValue] = chord == command.defaultChord ? nil : chord
        if overrides.isEmpty {
            defaults.removeObject(forKey: Self.defaultsKey)
        } else {
            defaults.set(try? JSONEncoder().encode(overrides), forKey: Self.defaultsKey)
        }
    }

    func resetAll() {
        overrides.removeAll()
        defaults.removeObject(forKey: Self.defaultsKey)
    }

    private func conflict(for chord: NavigationChord, except command: NavigationCommand) -> NavigationCommand? {
        NavigationCommand.allCases.first { $0 != command && self[$0] == chord }
    }
}
