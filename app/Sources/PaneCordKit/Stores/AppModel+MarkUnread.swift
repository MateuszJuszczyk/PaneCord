import Foundation

/// "Mark as Unread" on one message: moves the channel's read marker to just before it.
extension AppModel {
    /// The id the read marker moves to so `message` becomes the first unread one: the
    /// message before it in the loaded window, or the snowflake just below it.
    static func unreadCursor(for message: Message, in loaded: [Message]) -> Snowflake {
        let previous = loaded.last { $0.id < message.id && $0.delivery == .sent }
        return previous?.id ?? (message.id > 1 ? message.id - 1 : 1)
    }

    /// Pings (or, in a direct message, other people's messages) past `cursor` among the
    /// loaded messages. Discord does not work this badge out for a manual acknowledge.
    static func unreadMentionCount(after cursor: Snowflake, loaded: [Message], isPrivate: Bool,
                                   me: Snowflake?, currentCount: Int) -> Int {
        let past = loaded.filter { $0.id > cursor && $0.delivery == .sent }
        if isPrivate { return past.filter { $0.author.id != me }.count }
        return currentCount + past.filter { $0.mentionsMe }.count
    }

    /// Whether the menu offers "Mark as Unread" for this message: a sent message in the open
    /// channel whose read marker is known and not already just before it.
    public func canMarkUnread(_ message: Message) -> Bool {
        guard service.supportsReadStates, message.delivery == .sent, message.id != 0,
              message.channelID == selectedChannelID,
              let state = readStates.states[message.channelID], state.known,
              let acknowledged = state.acknowledgedID else { return false }
        let loaded = timelines[message.channelID]?.messages ?? []
        return acknowledged != Self.unreadCursor(for: message, in: loaded)
    }

    public func markUnread(_ message: Message) async {
        guard canMarkUnread(message) else { return }
        let channel = message.channelID
        let generation = selectionGeneration
        let loaded = timelines[channel]?.messages ?? []
        let cursor = Self.unreadCursor(for: message, in: loaded)
        let count = Self.unreadMentionCount(after: cursor, loaded: loaded, isPrivate: privateChannels.contains { $0.id == channel },
                                            me: currentUser?.id, currentCount: Int(clamping: readStates.states[channel]?.projectedMentionCount ?? 0))
        manualUnreadChannels.insert(channel)
        do {
            try await service.markUnread(channel: channel, cursor: cursor, mentionCount: count)
        } catch {
            if selectionGeneration == generation { manualUnreadChannels.remove(channel) }
            return
        }
        await refreshReadStates(ids: [channel])
    }
}
