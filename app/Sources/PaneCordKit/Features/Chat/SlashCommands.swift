import Foundation

/// Detects a `/command` query at the start of the composer and ranks the commands it
/// matches. Pure and synchronous, like `ComposerAutocomplete`, so the composer can
/// recompute it on every keystroke without touching the network.
enum SlashCommandAutocomplete {
    struct Token: Equatable, Sendable {
        /// The text after the slash, up to the caret.
        let query: String
        /// UTF-16 offsets of the whole token, including the slash.
        let start: Int
        let end: Int
    }

    static let limit = 12

    /// The token under the caret, or nil when the composer is not typing a command. The
    /// slash must open the buffer and the caret must stay inside the first word, so a slash
    /// in the middle of a message never opens the list.
    static func token(in text: String, caret: Int) -> Token? {
        let units = Array(text.utf16)
        guard units.first == 0x2F, caret >= 1, caret <= units.count else { return nil }
        guard !units[0..<caret].contains(where: isSeparator) else { return nil }
        var end = caret
        while end < units.count, !isSeparator(units[end]) { end += 1 }
        return Token(query: String(decoding: units[1..<caret], as: UTF16.self), start: 0, end: end)
    }

    /// Chat-input commands whose name matches the query, prefix matches first. Context-menu
    /// commands are not typed, so they never appear.
    static func suggestions(for query: String, commands: [ApplicationCommand]) -> [ApplicationCommand] {
        let chatInput = commands.filter { $0.kind == .chatInput }
        let query = query.lowercased()
        guard !query.isEmpty else { return Array(chatInput.prefix(limit)) }
        let prefix = chatInput.filter { $0.name.lowercased().hasPrefix(query) }
        let contains = chatInput.filter {
            !$0.name.lowercased().hasPrefix(query) && $0.name.lowercased().contains(query)
        }
        return Array((prefix + contains).prefix(limit))
    }

    private static func isSeparator(_ unit: UInt16) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D
    }
}

/// What choosing a command does next.
enum SlashCommandChoice: Equatable, Sendable {
    /// The command has required options, so the composer opens a form for them.
    case form(ApplicationCommand)
    /// The command needs no options, so the composer sends it straight away.
    case invoke(ApplicationCommand)

    static func of(_ command: ApplicationCommand) -> SlashCommandChoice {
        command.hasRequiredOptions ? .form(command) : .invoke(command)
    }
}

/// Composer-owned slash-command state. The highlighted row survives a narrowing query so
/// typing does not move the selection under the user's fingers.
@MainActor @Observable
final class SlashCommandModel {
    private(set) var suggestions: [ApplicationCommand] = []
    private(set) var selected = 0
    private(set) var token: SlashCommandAutocomplete.Token?

    var isVisible: Bool { !suggestions.isEmpty }

    func update(text: String, caret: Int, commands: [ApplicationCommand]) {
        guard let token = SlashCommandAutocomplete.token(in: text, caret: caret) else {
            clear()
            return
        }
        let next = SlashCommandAutocomplete.suggestions(for: token.query, commands: commands)
        let previous = suggestions.indices.contains(selected) ? suggestions[selected].id : nil
        self.token = token
        suggestions = next
        selected = next.firstIndex { $0.id == previous } ?? 0
    }

    func move(_ delta: Int) {
        guard !suggestions.isEmpty else { return }
        selected = (selected + delta + suggestions.count) % suggestions.count
    }

    /// Highlights one row, so a click accepts the row the user pressed.
    func select(_ index: Int) {
        guard suggestions.indices.contains(index) else { return }
        selected = index
    }

    /// The chosen command and the UTF-16 range its `/name ` replaces. Clears the list.
    func accept() -> (command: ApplicationCommand, insert: String, start: Int, end: Int)? {
        guard let token, suggestions.indices.contains(selected) else { return nil }
        let command = suggestions[selected]
        clear()
        return (command, command.insert, token.start, token.end)
    }

    func dismiss() { clear() }

    private func clear() {
        suggestions = []
        selected = 0
        token = nil
    }
}

/// The values a slash-command form collects, one field per required option.
@MainActor @Observable
final class SlashCommandForm: Identifiable {
    /// How one option is collected: a choice list is a picker, a boolean a toggle, an
    /// autocompleted option a text field with suggestions, and everything else free text.
    enum Control: Hashable, Sendable { case text, toggle, picker, autocomplete }

    struct Field: Identifiable, Hashable, Sendable {
        let option: CommandOption
        var text = ""
        var flag = false
        var selection = ""

        var id: String { option.name }

        var control: Control {
            if !option.choices.isEmpty { return .picker }
            if option.isAutocompletable { return .autocomplete }
            return option.kind == .boolean ? .toggle : .text
        }

        /// The value the field contributes, or nil when a required text field is empty.
        var value: String? {
            switch control {
            case .toggle: return flag ? "true" : "false"
            case .picker: return selection.isEmpty ? option.choices.first?.value : selection
            case .text, .autocomplete:
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
        }
    }

    let command: ApplicationCommand
    private(set) var fields: [Field]

    nonisolated var id: Snowflake { command.id }

    init(command: ApplicationCommand) {
        self.command = command
        fields = command.requiredOptions.map { option in
            var field = Field(option: option)
            if let first = option.choices.first { field.selection = first.value }
            return field
        }
    }

    var canSend: Bool { fields.allSatisfy { $0.value != nil } }

    func setText(_ text: String, for id: String) { update(id) { $0.text = text } }
    func setFlag(_ flag: Bool, for id: String) { update(id) { $0.flag = flag } }
    func setSelection(_ selection: String, for id: String) { update(id) { $0.selection = selection } }

    /// The option values in the order the command declares them.
    func values() -> [CommandOptionValue] {
        fields.compactMap { field in
            field.value.map { CommandOptionValue(name: field.option.name, value: $0) }
        }
    }

    private func update(_ id: String, _ change: (inout Field) -> Void) {
        guard let index = fields.firstIndex(where: { $0.id == id }) else { return }
        change(&fields[index])
    }
}
