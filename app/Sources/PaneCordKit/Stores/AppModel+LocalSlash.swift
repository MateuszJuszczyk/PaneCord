import Foundation

/// What the composer does after a local slash command ran.
enum LocalSlashOutcome: Equatable {
    case done
    /// Open the GIF picker, searching for this text.
    case openGIFs(String)
    /// Open the sticker picker, searching for this text.
    case openStickers(String)
    case failed(String)
}

extension AppModel {
    /// Whether `/nick` is offered here: in a server where the account may change its own nickname.
    public var canChangeOwnNickname: Bool {
        guard case .guild(let guild) = scope else { return false }
        return can(.changeNickname, in: guild)
    }

    /// The local slash commands the picker lists in the open conversation.
    func availableLocalSlashCommands() -> [LocalSlashCommand] {
        let inGuild: Bool = if case .guild = scope { true } else { false }
        return LocalSlashCommand.available(inGuild: inGuild, canChangeNickname: canChangeOwnNickname)
    }

    /// The user a `/msg` recipient names: a mention (`<@id>`), a raw id, or a name among the
    /// open conversation's members, the friends and the people already in a DM.
    func resolveRecipient(_ query: String) -> Snowflake? {
        var token = query
        if token.hasPrefix("<@"), token.hasSuffix(">") {
            token = String(token.dropFirst(2).dropLast())
            if token.hasPrefix("!") { token.removeFirst() }
        }
        if token.count >= 15, let id = UInt64(token), id > 0 { return id == currentUser?.id ? nil : id }
        let name = (query.hasPrefix("@") ? String(query.dropFirst()) : query).lowercased()
        guard !name.isEmpty, name != currentUser?.username.lowercased() else { return nil }
        let candidates = currentMembers.map(\.user) + friends.compactMap(\.user) + privateChannels.flatMap(\.recipients)
        return Self.uniqueRecipient(named: name, among: candidates, excluding: currentUser?.id)
    }

    static func uniqueRecipient(named name: String, among candidates: [User], excluding me: Snowflake?) -> Snowflake? {
        // The same person can occur in the guild, friends and several DMs.
        let logins = Set(candidates.filter { $0.username.lowercased() == name }.map(\.id))
        let matches = logins.isEmpty
            ? Set(candidates.filter { $0.displayName.lowercased() == name }.map(\.id))
            : logins
        guard matches.count == 1, let id = matches.first, id != me else { return nil }
        return id
    }

    /// Runs one local command that is not plain message text. `.send` is the composer's own
    /// send path, so it is never passed here.
    func performLocalSlash(_ action: LocalSlashCommand.Action) async -> LocalSlashOutcome {
        switch action {
        case .send:
            return .done
        case .gifs(let query):
            return .openGIFs(query)
        case .stickers(let query):
            return .openStickers(query)
        case .message(let recipient, let text):
            guard let user = resolveRecipient(recipient) else {
                return .failed(LocalizedString.string("slash.local.unknownUser", recipient))
            }
            if text.isEmpty {
                await messageFriend(user)
                return selectedPrivateChannel?.recipients.contains { $0.id == user } == true
                    ? .done : .failed(LocalizedString.string("slash.local.cantMessage", recipient))
            }
            return await sendDirectMessage(to: user, text: text)
                ? .done : .failed(LocalizedString.string("slash.local.cantMessage", recipient))
        case .nickname(let nick):
            guard canChangeOwnNickname, let me = currentUser else {
                return .failed(LocalizedString.string("slash.local.cantNick"))
            }
            if let nick, nick.count > 32 { return .failed(LocalizedString.string("slash.local.nickTooLong")) }
            memberLoadError = nil
            let done = await modifyMember(Member(user: me, roles: []), nick: nick, clearNick: nick == nil)
            return done ? .done : .failed(memberLoadError ?? LocalizedString.string("slash.local.cantNick"))
        }
    }
}
