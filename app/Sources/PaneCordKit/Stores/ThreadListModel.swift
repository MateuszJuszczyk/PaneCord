import Foundation
import Observation

public enum ThreadListKind: String, CaseIterable, Sendable {
    case active = "Active", publicArchive = "Public archive", joinedPrivateArchive = "Joined private"
}
public struct ArchivedThreadEntry: Sendable {
    public var channel: Channel
    public var archiveTimestamp: String?
    public init(channel: Channel, archiveTimestamp: String? = nil) {
        self.channel = channel; self.archiveTimestamp = archiveTimestamp
    }
}
public struct ArchivedThreadPage: Sendable {
    public var threads: [ArchivedThreadEntry]
    public var hasMore: Bool
    public init(threads: [ArchivedThreadEntry], hasMore: Bool) { self.threads = threads; self.hasMore = hasMore }
}

/// A bounded, presentation-owned page list. Old requests cannot publish into a new tab.
@Observable @MainActor final class ThreadListModel {
    private(set) var threads: [Channel] = []
    private(set) var loading = false
    private(set) var error: String?
    private(set) var canLoadMore = false
    private(set) var paginationNotice: String?
    private(set) var kind: ThreadListKind = .active
    private var cursor: String?
    private var generation = UUID()
    private let service: any DiscordClientService
    let guild: Snowflake
    let parent: Snowflake
    init(service: any DiscordClientService, guild: Snowflake, parent: Snowflake) {
        self.service = service; self.guild = guild; self.parent = parent
    }
    func reload(_ kind: ThreadListKind) async {
        generation = UUID(); self.kind = kind; threads = []; cursor = nil
        canLoadMore = kind != .active; paginationNotice = nil; loading = false; error = nil
        await load()
    }
    func cancel() { generation = UUID(); loading = false }
    /// Replaces one loaded thread in place, keeping its position. A thread that is
    /// not in the page is ignored, so a stale response cannot insert a row.
    func replace(_ channel: Channel) {
        guard let index = threads.firstIndex(where: { $0.id == channel.id }) else { return }
        threads[index] = channel
    }
    func load() async {
        guard !loading, threads.isEmpty || canLoadMore else { return }
        let ticket = generation, requestedKind = kind, requestedCursor = cursor
        loading = true; error = nil
        do {
            let entries: [ArchivedThreadEntry]
            let more: Bool
            if requestedKind == .active {
                entries = try await service.activeThreads(guild: guild, parent: parent).map { ArchivedThreadEntry(channel: $0) }
                more = false
            } else {
                let page = try await service.archivedThreads(guild: guild, parent: parent, kind: requestedKind, before: requestedCursor, limit: 50)
                entries = page.threads; more = page.hasMore
            }
            try Task.checkCancellation()
            guard ticket == generation else { return }
            var seen = Set(threads.map(\.id))
            for entry in entries where entry.channel.parentID == parent && entry.channel.guildID == guild {
                if seen.insert(entry.channel.id).inserted, threads.count < 500 { threads.append(entry.channel) }
            }
            let next = requestedKind == .publicArchive ? entries.last?.archiveTimestamp : entries.last.map { String($0.channel.id) }
            let advances = next != nil && next != requestedCursor
            canLoadMore = more && advances && !entries.isEmpty && threads.count < 500
            cursor = next
            if more && !canLoadMore {
                paginationNotice = threads.count >= 500 ? "Showing up to 500 threads. Reopen to refresh." : "More threads may exist, but this page has no advancing cursor. Reload to try again."
            }
        } catch {
            guard ticket == generation else { return }
            if !Task.isCancelled { self.error = ServiceErrorMessage.text(error) }
        }
        if ticket == generation { loading = false }
    }
}
