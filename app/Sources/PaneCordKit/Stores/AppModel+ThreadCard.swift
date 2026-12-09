import Foundation

/// What the card under a thread's starter message shows.
struct ThreadCardInfo: Equatable, Sendable {
    var id: Snowflake
    var name: String
    var messageCount: Int?
    /// When the newest message in the thread was sent, from its snowflake.
    var lastActivity: Date?
    var archived: Bool

    /// The time a snowflake id was minted: milliseconds since the Discord epoch (2015-01-01).
    static func date(ofSnowflake id: Snowflake) -> Date {
        Date(timeIntervalSince1970: Double((id >> 22) + 1_420_070_400_000) / 1000)
    }
}

extension AppModel {
    /// The card for a message that started a thread. A thread's channel id is its starter's
    /// message id, so a loaded thread under the same parent is the match. Nil for any message
    /// that has not started a thread this session knows about.
    func threadCard(for message: Message) -> ThreadCardInfo? {
        guard message.delivery == .sent, let thread = threads[message.id], thread.parentID == message.channelID,
              thread.guildID == message.guildID || message.guildID == nil else { return nil }
        return ThreadCardInfo(id: thread.id, name: thread.name, messageCount: thread.threadReplyCount.map(Int.init),
                              lastActivity: thread.latestMessageID.map(ThreadCardInfo.date(ofSnowflake:)),
                              archived: thread.threadArchived == true)
    }

    /// Opens the thread a card names.
    func openThreadCard(_ id: Snowflake) async {
        guard let thread = threads[id], let parent = thread.parentID else { return }
        if scope != .guild(thread.guildID) { await select(scope: .guild(thread.guildID)) }
        if selectedChannelID != parent { await select(channel: parent) }
        await openThread(thread, parent: parent, guild: thread.guildID)
    }
}
