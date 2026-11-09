import Foundation
import Observation

/// Paged history of one channel plus optimistic sends.
@MainActor @Observable
public final class ChannelTimeline {
    public let channelID: Snowflake
    public let pageSize: Int
    public private(set) var messages: [Message] = []
    public private(set) var items: [TimelineItem] = []
    public private(set) var hasMoreOlder = true
    public private(set) var isLoadingOlder = false
    public private(set) var isLoaded = false
    public private(set) var lastChange: TimelineChange = .reload
    /// Increments on every mutation, so views can cheaply detect changes.
    public private(set) var revision = 0
    public private(set) var lastError: String?

    @ObservationIgnored private let service: any DiscordClientService
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private var localSequence: UInt64 = 0

    public init(channelID: Snowflake, service: any DiscordClientService, pageSize: Int = 50, calendar: Calendar = .current) {
        self.channelID = channelID
        self.service = service
        self.pageSize = pageSize
        self.calendar = calendar
    }

    public func loadInitial() async {
        guard !isLoaded else { return }
        do {
            let page = try await service.messages(channel: channelID, before: nil, limit: pageSize)
            isLoaded = true
            hasMoreOlder = page.count == pageSize
            commit(page, change: .reload)
        } catch {
            lastError = "\(error)"
        }
    }

    /// Fetches the page before the oldest loaded message. Concurrent calls are coalesced.
    public func loadOlder() async {
        guard isLoaded, hasMoreOlder, !isLoadingOlder, let oldest = messages.first(where: { $0.delivery == .sent }) else { return }
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        do {
            let page = try await service.messages(channel: channelID, before: oldest.id, limit: pageSize)
            hasMoreOlder = page.count == pageSize
            let known = Set(messages.map(\.id))
            let fresh = page.filter { !known.contains($0.id) }
            guard !fresh.isEmpty else { return }
            commit(fresh + messages, change: .prepend(count: fresh.count))
        } catch {
            lastError = "\(error)"
        }
    }

    /// Optimistic send: the message appears immediately as `.sending`, then is replaced by
    /// the server copy (matched by nonce) or marked `.failed`.
    @discardableResult
    public func send(_ text: String, author: User, replyTo: Snowflake? = nil) async -> Bool {
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return false }
        localSequence += 1
        let now = Date()
        let nonce = "\(channelID)-\(Int(now.timeIntervalSince1970 * 1000))-\(localSequence)"
        let localID = SnowflakeCodec.make(date: max(now, (messages.last?.timestamp ?? now).addingTimeInterval(0.001)), sequence: 0x3F_0000 + localSequence)
        let pending = Message(id: localID, channelID: channelID, author: author, content: content, timestamp: now, nonce: nonce, delivery: .sending)
        commit(messages + [pending], change: .append(fromMe: true))
        return await deliver(MessageDraft(content: content, nonce: nonce, replyTo: replyTo))
    }

    /// Re-sends a failed optimistic message.
    @discardableResult
    public func retry(nonce: String) async -> Bool {
        guard let index = messages.firstIndex(where: { $0.nonce == nonce && $0.delivery == .failed }) else { return false }
        var updated = messages
        updated[index].delivery = .sending
        commit(updated, change: .update)
        return await deliver(MessageDraft(content: updated[index].content, nonce: nonce, replyTo: updated[index].reply?.messageID))
    }

    /// Inserts a message that arrived from elsewhere (gateway MESSAGE_CREATE).
    public func receive(_ message: Message) {
        guard !messages.contains(where: { $0.id == message.id }) else { return }
        commit(messages + [message], change: .append(fromMe: false))
    }

    private func deliver(_ draft: MessageDraft) async -> Bool {
        do {
            let sent = try await service.sendMessage(channel: channelID, draft: draft)
            var updated = messages
            if let index = updated.firstIndex(where: { $0.nonce == draft.nonce }) {
                updated.remove(at: index)
            }
            // Keep ordering by id; the server copy belongs at the end in practice.
            let insertAt = updated.lastIndex(where: { $0.id <= sent.id && $0.delivery == .sent }).map { $0 + 1 } ?? updated.count
            updated.insert(sent, at: min(insertAt, updated.count))
            commit(updated, change: .update)
            return true
        } catch {
            var updated = messages
            if let index = updated.firstIndex(where: { $0.nonce == draft.nonce }) { updated[index].delivery = .failed }
            commit(updated, change: .update)
            lastError = "\(error)"
            return false
        }
    }

    private func commit(_ newMessages: [Message], change: TimelineChange) {
        messages = newMessages
        items = Timeline.build(newMessages, calendar: calendar)
        lastChange = change
        revision += 1
    }
}
