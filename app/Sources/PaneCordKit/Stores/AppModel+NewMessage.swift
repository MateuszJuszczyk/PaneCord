import Foundation

/// The New Message picker: one person opens (or creates) a DM, several start a group DM.
extension AppModel {
    /// Discord allows at most nine recipients besides the account itself.
    static let maximumGroupRecipients = 9

    enum NewMessageAction: Equatable {
        case none, direct, group, tooMany

        init(selected count: Int) {
            switch count {
            case ..<1: self = .none
            case 1: self = .direct
            case 2...AppModel.maximumGroupRecipients: self = .group
            default: self = .tooMany
            }
        }
    }

    /// People the account can message without a request: friends first-class, plus everyone it
    /// already talks to in a one-to-one DM. Bots are left out, the account itself too.
    static func newMessageCandidates(friends: [RelationshipEntry], channels: [PrivateChannel], me: Snowflake?) -> [User] {
        var seen = Set<Snowflake>()
        var result: [User] = []
        func add(_ user: User) {
            guard user.id != me, !user.isBot, seen.insert(user.id).inserted else { return }
            result.append(user)
        }
        friends.filter { $0.kind == 1 }.compactMap(\.user).forEach(add)
        channels.filter { !$0.isGroup && !$0.isMessageRequest }.flatMap(\.recipients).forEach(add)
        return result.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    static func filterCandidates(_ users: [User], query: String) -> [User] {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return users }
        return users.filter { $0.displayName.localizedCaseInsensitiveContains(value) || $0.username.localizedCaseInsensitiveContains(value) }
    }

    public var newMessageCandidates: [User] {
        Self.newMessageCandidates(friends: friends, channels: privateChannels, me: currentUser?.id)
    }

    /// Opens the DM with one person and switches to it. False when it could not be opened.
    @discardableResult
    public func openDirectMessage(with user: Snowflake) async -> Bool {
        do { return try await resolveAndOpenDM(user) != nil }
        catch { return false } // The picker shows its own failure line.
    }

    func resolveAndOpenDM(_ user: Snowflake) async throws -> Snowflake? {
        guard !isRetired, user != 0, user != currentUser?.id else { return nil }
        let intent = beginNavigationIntent(), selection = selectionGeneration, epoch = resetGeneration
        let channel = try await service.openDM(user: user)
        guard !Task.isCancelled, !isRetired, epoch == resetGeneration, intent == navigationIntent,
              selection == selectionGeneration, !channel.isGroup,
              channel.recipients.isEmpty || (channel.recipients.count == 1 && channel.recipients[0].id == user) else { return nil }
        if !privateChannels.contains(where: { $0.id == channel.id }) { privateChannels.insert(channel, at: 0) }
        await open(channel: channel.id)
        guard !isRetired, !Task.isCancelled, epoch == resetGeneration, selectedChannelID == channel.id else { return nil }
        return channel.id
    }

    /// Starts the right conversation for the chosen people: a DM for one, a group for several.
    @discardableResult
    public func startConversation(with users: [Snowflake]) async -> Bool {
        let unique = Array(Set(users))
        switch NewMessageAction(selected: unique.count) {
        case .direct: return await openDirectMessage(with: unique[0])
        case .group: return await createGroupDM(recipients: unique) != nil
        case .none, .tooMany: return false
        }
    }
}
