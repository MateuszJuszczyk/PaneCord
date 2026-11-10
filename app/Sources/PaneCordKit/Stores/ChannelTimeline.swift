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
    @ObservationIgnored private var isLoadingInitial = false
    @ObservationIgnored private var localSequence: UInt64 = 0

    public init(channelID: Snowflake, service: any DiscordClientService, pageSize: Int = 50, calendar: Calendar = .current) {
        self.channelID = channelID
        self.service = service
        self.pageSize = pageSize
        self.calendar = calendar
    }

    public func loadInitial() async {
        guard !isLoaded, !isLoadingInitial else { return }
        lastError = nil
        isLoadingInitial = true
        defer { isLoadingInitial = false }
        let baseline = Dictionary(uniqueKeysWithValues: messages.map { ($0.id, $0) })
        do {
            let page = try await service.messages(channel: channelID, before: nil, limit: pageSize)
            isLoaded = true
            hasMoreOlder = page.count == pageSize
            commit(merge(page: page, baseline: baseline), change: .reload)
        } catch {
            lastError = ServiceErrorMessage.text(error)
        }
    }

    /// Reconcile the newest page whenever a cached live channel becomes active again.
    public func refreshLatest() async {
        guard isLoaded else { await loadInitial(); return }
        lastError = nil
        let baseline = Dictionary(uniqueKeysWithValues: messages.map { ($0.id, $0) })
        do {
            let page = try await service.messages(channel: channelID, before: nil, limit: pageSize)
            // Start a contiguous newest window so absence never leaves an unpageable gap.
            let changed = messages.filter { $0.delivery != .sent || baseline[$0.id] != $0 }
            messages = changed
            hasMoreOlder = page.count == pageSize
            commit(merge(page: page, baseline: baseline), change: .reload)
        } catch { lastError = ServiceErrorMessage.text(error) }
    }
    private func merge(page: [Message], baseline: [Snowflake: Message]) -> [Message] {
        // Newer gateway data wins over an overlapping REST snapshot.
        var result = messages
        for message in page {
            if let index = result.firstIndex(where: { $0.id == message.id || (message.nonce != nil && $0.nonce == message.nonce) }) {
                if result[index].delivery != .sent || baseline[result[index].id] == result[index] { result[index] = message }
            } else { result.append(message) }
        }
        return result.sorted { $0.id < $1.id }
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
            lastError = ServiceErrorMessage.text(error)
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
        let nonce = String(SnowflakeCodec.make(date: now, sequence: localSequence))
        let localID = SnowflakeCodec.make(date: max(now, (messages.last?.timestamp ?? now).addingTimeInterval(0.001)), sequence: 0x3F_0000 + localSequence)
        let reply = replyTo.map { id in
            messages.first(where: { $0.id == id }).map { ReplyPreview(messageID: id, author: $0.author, excerpt: $0.content, hasMedia: !$0.attachments.isEmpty) }
                ?? ReplyPreview(messageID: id, author: author, excerpt: "", state: .unknown)
        }
        let pending = Message(id: localID, channelID: channelID, author: author, content: content, timestamp: now, reply: reply, nonce: nonce, delivery: .sending)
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
        var updated = messages
        if let index = updated.firstIndex(where: { $0.id == message.id || (message.nonce != nil && $0.nonce == message.nonce) }) {
            updated[index] = message
            commit(updated.sorted { $0.id < $1.id }, change: .update)
        } else {
            commit((updated + [message]).sorted { $0.id < $1.id }, change: .append(fromMe: false))
        }
    }

    /// Removes a deleted message (gateway MESSAGE_DELETE).
    public func remove(id: Snowflake) {
        guard messages.contains(where: { $0.id == id }) else { return }
        commit(messages.filter { $0.id != id }, change: .update)
    }

    /// Refreshes presence and profile data. The per-message name and avatar (guild nick,
    /// guild avatar) from the payload are kept.
    public func updateUsers(_ users: [Snowflake: User]) {
        var updated = messages
        var changed = false
        for index in updated.indices {
            guard var user = users[updated[index].author.id] else { continue }
            let current = updated[index].author
            if !current.displayName.isEmpty { user.displayName = current.displayName }
            if let avatar = current.avatarURL { user.avatarURL = avatar }
            if user != current { updated[index].author = user; changed = true }
        }
        if changed { commit(updated, change: .update) }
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
            if !updated.contains(where: { $0.id == sent.id }) {
                updated.insert(sent, at: min(insertAt, updated.count))
            }
            commit(updated, change: .update)
            return true
        } catch {
            var updated = messages
            if let index = updated.firstIndex(where: { $0.nonce == draft.nonce }) { updated[index].delivery = .failed }
            commit(updated, change: .update)
            lastError = ServiceErrorMessage.text(error)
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
