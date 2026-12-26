import Foundation

/// "Mark as Unread" on one message: moves the channel's read marker to just before it.
extension AppModel {
    /// The id the read marker moves to so `message` becomes the first unread one: the
    /// message before it in the loaded window, or the snowflake just below it.
    static func unreadCursor(for message: Message, in loaded: [Message]) -> Snowflake {
        let previous = loaded.last { $0.id < message.id && $0.delivery == .sent }
        return previous?.id ?? (message.id > 1 ? message.id - 1 : 1)
    }

    /// The guild mention badge after moving the read marker to `cursor`: the server's
    /// projected count (`currentCount`, mentions past `acknowledgedID`) adjusted by the
    /// loaded mentions the move newly covers or uncovers — never both sides at once, so
    /// mentions already in the projection are not counted twice. Discord does not work
    /// this badge out for a manual acknowledge.
    static func unreadMentionCount(after cursor: Snowflake, loaded: [Message], isPrivate: Bool,
                                   me: Snowflake?, currentCount: Int, acknowledgedID: Snowflake) -> Int {
        let sent = loaded.filter { $0.delivery == .sent }
        if isPrivate {
            return sent.filter { $0.id > cursor && $0.author.id != me }.count
        }
        func pings(after lower: Snowflake, through upper: Snowflake) -> Int {
            guard lower < upper else { return 0 }
            return sent.filter { $0.id > lower && $0.id <= upper && $0.mentionsMe }.count
        }
        // Marker moves back: pings in (cursor, acknowledgedID] become unread and were not
        // in the projection. Marker moves forward: pings in (acknowledgedID, cursor] stop
        // being unread and were. At most one range is non-empty.
        let adjusted = currentCount + pings(after: cursor, through: acknowledgedID)
            - pings(after: acknowledgedID, through: cursor)
        return max(0, adjusted)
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
        guard let state = readStates.states[channel], let acknowledged = state.acknowledgedID else { return }
        let dm = privateChannels.first { $0.id == channel }
        let sent = loaded.filter { $0.delivery == .sent }
        let newest = sent.last?.id ?? 0
        var history = loaded
        if let dm {
            if timelines[channel]?.contextTarget != nil || max(dm.latestMessageID ?? 0, acknowledged) > newest {
                guard let tail = await unreadHistory(channel: channel, after: newest, through: nil) else { return }
                history += tail
            }
        } else if acknowledged > newest || (acknowledged < cursor && acknowledged < (sent.first?.id ?? cursor)) {
            let lower = acknowledged > newest ? newest : acknowledged
            guard let missing = await unreadHistory(channel: channel, after: lower, through: max(cursor, acknowledged)) else { return }
            history = acknowledged > newest ? loaded + missing : missing
        }
        guard selectionGeneration == generation, readStates.states[channel] == state, !Task.isCancelled else { return }
        let count = Self.unreadMentionCount(after: cursor, loaded: history, isPrivate: dm != nil,
                                            me: currentUser?.id, currentCount: Int(clamping: state.projectedMentionCount ?? 0),
                                            acknowledgedID: acknowledged)
        manualUnreadChannels.insert(channel)
        do {
            try await service.markUnread(channel: channel, cursor: cursor, mentionCount: count)
        } catch {
            if selectionGeneration == generation { manualUnreadChannels.remove(channel) }
            return
        }
        await refreshReadStates(ids: [channel])
    }

    /// Read missing pages without moving the visible window. Never submit a partial count.
    private func unreadHistory(channel: Snowflake, after start: Snowflake, through end: Snowflake?) async -> [Message]? {
        var result: [Message] = []
        var after = start
        let limit = 100
        for _ in 0..<10 {
            guard !Task.isCancelled,
                  let page = try? await service.messages(channel: channel, after: after, limit: limit) else { return nil }
            let newer = page.filter { $0.channelID == channel && $0.id > after }
            result += newer
            if page.count < limit { return result }
            guard let next = newer.map(\.id).max() else { return nil }
            if let end, next >= end { return result }
            after = next
        }
        return nil
    }
}
