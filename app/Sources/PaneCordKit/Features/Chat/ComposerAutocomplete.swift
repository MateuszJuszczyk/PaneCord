import Foundation

/// One autocomplete candidate for the composer.
struct ComposerSuggestion: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable { case member, role, channel, emoji }
    let id: String
    let kind: Kind
    let title: String
    let subtitle: String?
    /// The token that replaces the typed query.
    let insert: String
    let avatarURL: URL?
    let color: UInt32?
    let symbol: String
    /// A literal character to show instead of `symbol`, used by unicode emoji.
    var preview: String? = nil
}

/// Detects the `@`/`#`/`:` token at the caret and ranks candidates. Pure and synchronous so
/// the composer can recompute it on every keystroke without touching the network.
enum ComposerAutocomplete {
    struct Token: Equatable, Sendable {
        enum Kind: Equatable, Sendable { case member, channel, emoji }
        let kind: Kind
        let query: String
        /// UTF-16 offsets of the whole token, including the sigil.
        let start: Int
        let end: Int
    }

    static let limit = 8
    /// Longer words are ordinary text, not a query; scanning them would only cost time.
    static let maxQueryLength = 32
    /// Emoji names are short, and a single letter after `:` is usually punctuation.
    static let minEmojiQueryLength = 2

    /// The token under the caret, or nil when the caret is not inside an `@`/`#`/`:` word.
    /// The sigil must open the word, so `mail@example` and `https://` never trigger.
    static func token(in text: String, caret: Int) -> Token? {
        let units = Array(text.utf16)
        guard caret > 0, caret <= units.count else { return nil }
        var start = caret
        while start > 0, !isSeparator(units[start - 1]) { start -= 1 }
        guard start < caret else { return nil }
        let kind: Token.Kind
        switch units[start] {
        case 0x40: kind = .member
        case 0x23: kind = .channel
        case 0x3A: kind = .emoji
        default: return nil
        }
        let queryStart = start + 1
        guard caret - queryStart <= maxQueryLength else { return nil }
        let query = String(decoding: units[queryStart..<caret], as: UTF16.self)
        // A second sigil means the user is typing a new token, not extending this one.
        guard !query.contains("@"), !query.contains("#"), !query.contains(":") else { return nil }
        if kind == .emoji, query.count < minEmojiQueryLength { return nil }
        return Token(kind: kind, query: query, start: start, end: caret)
    }

    static func suggestions(
        for token: Token,
        members: [Member],
        channels: [Channel],
        roles: [Role] = [],
        emojis: [CustomEmoji] = []
    ) -> [ComposerSuggestion] {
        let query = token.query.lowercased()
        switch token.kind {
        case .member:
            var prefix: [ComposerSuggestion] = []
            var contains: [ComposerSuggestion] = []
            prefix.reserveCapacity(limit)
            func collect(_ make: () -> ComposerSuggestion, _ k1: String, _ k2: String? = nil) {
                if query.isEmpty {
                    if prefix.count < limit { prefix.append(make()) }
                    return
                }
                let l1 = k1.lowercased()
                let l2 = k2?.lowercased()
                if l1.hasPrefix(query) || l2?.hasPrefix(query) == true {
                    if prefix.count < limit { prefix.append(make()) }
                } else if contains.count < limit && (l1.contains(query) || l2?.contains(query) == true) {
                    contains.append(make())
                }
            }
            for member in members {
                if prefix.count == limit { break }
                collect({
                    ComposerSuggestion(id: "member:\(member.id)", kind: .member,
                                       title: member.displayName,
                                       subtitle: "@\(member.user.username)",
                                       insert: "<@\(member.id)>",
                                       avatarURL: member.user.avatarURL,
                                       color: member.colorRole?.color,
                                       symbol: "person.fill")
                }, member.displayName, member.user.username)
            }
            // Roles share the `@` list, so a role whose name matches the query outranks a
            // member that only contains it.
            for role in roles {
                if prefix.count == limit { break }
                collect({
                    ComposerSuggestion(id: "role:\(role.id)", kind: .role,
                                       title: role.name,
                                       subtitle: LocalizedString.string("chat.composer.role"),
                                       insert: "<@&\(role.id)>",
                                       avatarURL: nil,
                                       color: role.color,
                                       symbol: "person.3.fill")
                }, role.name)
            }
            let needed = limit - prefix.count
            if needed > 0 { prefix.append(contentsOf: contains.prefix(needed)) }
            return prefix
        case .channel:
            var prefix: [ComposerSuggestion] = []
            var contains: [ComposerSuggestion] = []
            prefix.reserveCapacity(limit)
            for channel in channels where channel.kind != .category {
                if prefix.count == limit { break }
                let make = {
                    ComposerSuggestion(id: "channel:\(channel.id)", kind: .channel,
                                       title: channel.name,
                                       subtitle: channel.threadKind == nil ? nil : LocalizedString.string("chat.composer.thread"),
                                       insert: "<#\(channel.id)>",
                                       avatarURL: nil,
                                       color: nil,
                                       symbol: channel.kind == .voice ? "speaker.wave.2.fill" : "number")
                }
                if query.isEmpty {
                    prefix.append(make())
                } else {
                    let lowered = channel.name.lowercased()
                    if lowered.hasPrefix(query) {
                        prefix.append(make())
                    } else if contains.count < limit && lowered.contains(query) {
                        contains.append(make())
                    }
                }
            }
            let needed = limit - prefix.count
            if needed > 0 { prefix.append(contentsOf: contains.prefix(needed)) }
            return prefix
        case .emoji:
            // Unavailable server emoji stay out of the list: Discord rejects sending them.
            // Server emoji rank ahead of unicode shortcodes because they are server-specific.
            var prefix: [ComposerSuggestion] = []
            var contains: [ComposerSuggestion] = []
            prefix.reserveCapacity(limit)
            for emoji in emojis where emoji.available {
                if prefix.count == limit { break }
                let make = {
                    ComposerSuggestion(id: "emoji:\(emoji.id)", kind: .emoji,
                                       title: emoji.name,
                                       subtitle: emoji.animated ? LocalizedString.string("members.emoji.badgeAnimated") : nil,
                                       insert: emoji.token,
                                       avatarURL: emoji.url,
                                       color: nil,
                                       symbol: "face.smiling")
                }
                if query.isEmpty {
                    prefix.append(make())
                } else {
                    let lowered = emoji.name.lowercased()
                    if lowered.hasPrefix(query) {
                        prefix.append(make())
                    } else if contains.count < limit && lowered.contains(query) {
                        contains.append(make())
                    }
                }
            }
            if prefix.count < limit {
                for entry in UnicodeEmoji.suggestions(for: query, limit: limit) {
                    if prefix.count == limit { break }
                    let suggestion = ComposerSuggestion(id: "unicode:\(entry.name)", kind: .emoji,
                                                        title: entry.name,
                                                        subtitle: nil,
                                                        insert: entry.character,
                                                        avatarURL: nil,
                                                        color: nil,
                                                        symbol: "face.smiling",
                                                        preview: entry.character)
                    if query.isEmpty || entry.name.hasPrefix(query) {
                        prefix.append(suggestion)
                    } else if contains.count < limit {
                        contains.append(suggestion)
                    }
                }
            }
            let needed = limit - prefix.count
            if needed > 0 { prefix.append(contentsOf: contains.prefix(needed)) }
            return prefix
        }
    }

    private static func isSeparator(_ unit: UInt16) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D
    }
}

/// Composer-owned autocomplete state. The highlighted row survives a narrowing query so
/// typing does not move the selection under the user's fingers.
@MainActor @Observable
final class ComposerAutocompleteModel {
    private(set) var suggestions: [ComposerSuggestion] = []
    private(set) var selected = 0
    private(set) var token: ComposerAutocomplete.Token?

    var isVisible: Bool { !suggestions.isEmpty }

    func update(
        text: String,
        caret: Int?,
        members: [Member],
        channels: [Channel],
        roles: [Role] = [],
        emojis: [CustomEmoji] = []
    ) {
        guard let caret, let token = ComposerAutocomplete.token(in: text, caret: caret) else {
            clear()
            return
        }
        let next = ComposerAutocomplete.suggestions(for: token, members: members, channels: channels,
                                                    roles: roles, emojis: emojis)
        let previous = suggestions.indices.contains(selected) ? suggestions[selected].id : nil
        self.token = token
        suggestions = next
        selected = next.firstIndex { $0.id == previous } ?? 0
    }

    func move(_ delta: Int) {
        let count = suggestions.count
        guard count > 0 else { return }
        selected = ((selected + delta) % count + count) % count
    }

    /// Highlights one row, so a click accepts the row the user pressed.
    func select(_ index: Int) {
        guard suggestions.indices.contains(index) else { return }
        selected = index
    }

    /// The token to insert and the UTF-16 range it replaces. Clears the list. A trailing space
    /// keeps the next keystroke outside the token, matching Discord.
    func accept() -> (insert: String, start: Int, end: Int)? {
        guard let token, suggestions.indices.contains(selected) else { return nil }
        let suggestion = suggestions[selected]
        clear()
        return (suggestion.insert + " ", token.start, token.end)
    }

    func dismiss() { clear() }

    private func clear() {
        suggestions = []
        selected = 0
        token = nil
    }
}
