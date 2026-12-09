import Foundation

/// The slash commands the client runs itself, like Discord's built-in `/shrug` and `/me`.
/// Pure and synchronous: parsing a draft and turning it into an action never touches the
/// network, so the composer can use it on every keystroke and on send.
enum LocalSlashCommand: String, CaseIterable, Sendable {
    case gif, me, msg, nick, shrug, spoiler, sticker, tableflip, unflip

    /// What running a command does.
    enum Action: Equatable, Sendable {
        /// Sends this text as an ordinary message.
        case send(String)
        /// Opens the GIF picker, searching for the text.
        case gifs(String)
        /// Opens the sticker picker, searching for the text.
        case stickers(String)
        /// Opens (or creates) a DM with whoever `recipient` names and sends `text` there.
        case message(recipient: String, text: String)
        /// Sets the account's nickname in this server, or clears it with nil.
        case nickname(String?)
    }

    enum Failure: Error, Equatable, Sendable {
        case needsText, needsRecipient, tooLong, searchTooLong
        var message: String {
            switch self {
            case .needsText: LocalizedString.string("slash.local.needsText")
            case .needsRecipient: LocalizedString.string("slash.local.needsRecipient")
            case .tooLong: LocalizedString.string("slash.local.tooLong")
            case .searchTooLong: LocalizedString.string("slash.local.searchTooLong")
            }
        }
    }

    struct Invocation: Equatable, Sendable {
        let command: LocalSlashCommand
        let arguments: String
    }

    static let maximumContent = 2000
    static let maximumSearch = 64
    /// Local commands carry ids at the very top of the snowflake range, which no real command
    /// reaches, so the picker can tell them apart from application commands.
    private static let idBase = UInt64.max - 64

    /// Markdown-escaped, so the emoticon survives message rendering.
    static let shrugText = #"¯\\\_(ツ)\_/¯"#
    static let tableflipText = "(╯°□°)╯︵ ┻━┻"
    static let unflipText = "┬─┬ ノ( ゜-゜ノ)"

    var syntheticID: Snowflake { Self.idBase + UInt64(Self.allCases.firstIndex(of: self) ?? 0) }

    static func isLocal(_ id: Snowflake) -> Bool { id >= idBase && id <= idBase + UInt64(allCases.count) }

    /// The commands the picker offers in this conversation. `/nick` needs a server and the
    /// permission to change the account's own nickname there.
    static func available(inGuild: Bool, canChangeNickname: Bool) -> [LocalSlashCommand] {
        allCases.filter { $0 != .nick || (inGuild && canChangeNickname) }
    }

    /// The picker rows for these commands, shaped like application commands so the list view
    /// and ranking need no second path.
    static func catalog(_ commands: [LocalSlashCommand]) -> [ApplicationCommand] {
        commands.map {
            ApplicationCommand(id: $0.syntheticID, applicationID: nil, name: $0.rawValue,
                               description: LocalizedString.string("slash.local.\($0.rawValue)"))
        }
    }

    /// The command a draft starts with, or nil when it is ordinary text or an unknown
    /// command (which stays free for application-command lookup).
    static func parse(_ draft: String) -> Invocation? {
        guard draft.hasPrefix("/") else { return nil }
        let body = draft.dropFirst()
        let end = body.firstIndex(where: \.isWhitespace) ?? body.endIndex
        guard let command = LocalSlashCommand(rawValue: String(body[..<end])) else { return nil }
        return Invocation(command: command, arguments: body[end...].trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func action(for invocation: Invocation) -> Result<Action, Failure> {
        let text = invocation.arguments
        if text.count > maximumContent { return .failure(.tooLong) }
        let content: String
        switch invocation.command {
        case .gif, .sticker:
            guard text.count <= maximumSearch else { return .failure(.searchTooLong) }
            return .success(invocation.command == .gif ? .gifs(text) : .stickers(text))
        case .msg:
            let end = text.firstIndex(where: \.isWhitespace) ?? text.endIndex
            let recipient = String(text[..<end])
            guard !recipient.isEmpty else { return .failure(.needsRecipient) }
            return .success(.message(recipient: recipient, text: text[end...].trimmingCharacters(in: .whitespacesAndNewlines)))
        case .nick:
            return .success(.nickname(text.isEmpty ? nil : text))
        case .me, .spoiler:
            guard !text.isEmpty else { return .failure(.needsText) }
            content = invocation.command == .me ? "*\(text)*" : "||\(text)||"
        case .shrug, .tableflip, .unflip:
            let emoticon = invocation.command == .shrug ? shrugText : invocation.command == .tableflip ? tableflipText : unflipText
            content = text.isEmpty ? emoticon : "\(text) \(emoticon)"
        }
        return content.count > maximumContent ? .failure(.tooLong) : .success(.send(content))
    }
}
