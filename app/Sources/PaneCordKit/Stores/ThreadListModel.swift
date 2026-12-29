import Foundation
import Observation

public enum ThreadListKind: String, CaseIterable, Sendable {
    case active, publicArchive, joinedPrivateArchive

    public var title: String {
        switch self {
        case .active: LocalizedString.string("forum.list.active")
        case .publicArchive: LocalizedString.string("chat.threads.publicArchive")
        case .joinedPrivateArchive: LocalizedString.string("chat.threads.joinedPrivate")
        }
    }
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
public struct ActiveForumPostPage: Sendable {
    public let threads: [Channel]
    public let nextOffset: UInt32?
    public let pinnedThreadIDs: Set<Snowflake>
    public let starterMessages: [Snowflake: Message]

    public init(threads: [Channel], nextOffset: UInt32?,
                pinnedThreadIDs: Set<Snowflake> = [], starterMessages: [Snowflake: Message] = [:]) {
        self.threads = threads
        self.nextOffset = nextOffset
        self.pinnedThreadIDs = pinnedThreadIDs
        self.starterMessages = starterMessages
    }
}

/// A bounded, presentation-owned page list. Old requests cannot publish into a new tab.
@Observable @MainActor final class ThreadListModel {
    private struct ForumPostChange {
        var latestMessageID: Snowflake?
        var highestMessageEvent: Snowflake?
        var replyCount: UInt32?
        var pinned: Bool?
        var archived: Bool?
        var removed = false
        var visible: Bool?

        var hidesPost: Bool { removed || visible == false || archived == true }

        func apply(to channel: inout Channel) {
            if let latestMessageID, latestMessageID > (channel.latestMessageID ?? 0) {
                channel.latestMessageID = latestMessageID
            }
            channel.threadReplyCount = replyCount ?? channel.threadReplyCount
            channel.threadArchived = archived ?? channel.threadArchived
        }
    }

    private(set) var threads: [Channel] = []
    private(set) var pinnedThreadIDs: Set<Snowflake> = []
    private(set) var starterMessages: [Snowflake: Message] = [:]
    private(set) var loading = false
    private(set) var error: String?
    private(set) var canLoadMore = false
    private(set) var paginationNotice: String?
    private(set) var kind: ThreadListKind = .active
    private let usesForumPages: Bool
    private var cursor: String?
    private var forumOffset: UInt32? = 0
    private var generation = UUID()
    @ObservationIgnored private var forumChanges: [Snowflake: ForumPostChange] = [:]
    private let service: any DiscordClientService
    let guild: Snowflake
    let parent: Snowflake
    init(service: any DiscordClientService, guild: Snowflake, parent: Snowflake, usesForumPages: Bool = false) {
        self.service = service; self.guild = guild; self.parent = parent
        self.usesForumPages = usesForumPages
    }
    func reset(_ kind: ThreadListKind, preservingForumChanges: Bool = false) {
        generation = UUID(); self.kind = kind; threads = []; cursor = nil
        pinnedThreadIDs = []; starterMessages = [:]
        if !preservingForumChanges { forumChanges.removeAll() }
        forumOffset = 0
        canLoadMore = kind != .active; paginationNotice = nil; loading = false; error = nil
    }
    func reload(_ kind: ThreadListKind, preservingForumChanges: Bool = false) async {
        reset(kind, preservingForumChanges: preservingForumChanges)
        await load()
    }
    func cancel() { generation = UUID(); loading = false }
    /// Replaces one loaded thread in place, keeping its position. A thread that is
    /// not in the page is ignored, so a stale response cannot insert a row.
    func replace(_ channel: Channel) {
        guard let index = threads.firstIndex(where: { $0.id == channel.id }) else { return }
        threads[index] = channel
    }

    /// Local result of a pin or delete the account just made; the gateway echoes it later.
    func setPinned(_ pinned: Bool, for id: Snowflake) { setForumPin(pinned, for: id) }
    func removePost(_ id: Snowflake) { removeForumPost(id, at: threads.firstIndex { $0.id == id }) }

    func applyForumActivity(_ activity: ForumActivity) -> Bool {
        guard activity.latestMessageID != nil || activity.replyCount != nil || activity.pinned != nil ||
                activity.archived != nil || activity.removed || activity.visible != nil else { return false }
        let id = activity.threadID
        let index = threads.firstIndex { $0.id == id }
        guard index != nil || loading || forumOffset == 0 || activity.mayInsert ||
                activity.removed || activity.visible == false || activity.archived != nil || forumChanges[id] != nil else { return false }

        var change = forumChanges[id] ?? ForumPostChange()
        let latest = activity.latestMessageID ?? 0
        let currentLatest = index.flatMap { threads[$0].latestMessageID } ?? 0
        let advancesActivity = latest > max(change.highestMessageEvent ?? 0, currentLatest)
        if latest > (change.highestMessageEvent ?? 0) { change.highestMessageEvent = latest }
        if advancesActivity {
            change.latestMessageID = latest
        }
        if let count = activity.replyCount { change.replyCount = UInt32(clamping: count) }
        change.pinned = activity.pinned ?? change.pinned
        change.archived = activity.archived ?? change.archived
        change.removed = change.removed || activity.removed
        if activity.visible == false { change.visible = false }
        rememberForumChange(change, for: id)

        if change.hidesPost {
            removeForumPost(id, at: index)
        } else if let index {
            var post = threads[index]
            change.apply(to: &post)
            if threads[index] != post { threads[index] = post }
            if let pinned = activity.pinned { setForumPin(pinned, for: id) }
        }
        return advancesActivity
    }

    func isVisibilityRevoked(_ id: Snowflake) -> Bool { forumChanges[id]?.visible == false }

    func isHiddenForumPost(_ id: Snowflake) -> Bool { forumChanges[id]?.hidesPost == true }

    func mergeForumPost(_ metadata: ForumPostMetadata, mayInsert: Bool, latestMessageID: Snowflake?, confirmsVisibility: Bool = false) {
        let channel = metadata.channel
        let id = channel.id
        guard channel.guildID == guild, channel.parentID == parent,
              channel.threadKind == .public || channel.threadKind == .announcement else { return }
        var change = forumChanges[id] ?? ForumPostChange()
        if confirmsVisibility { change.visible = true }
        guard !change.hidesPost else { return }
        let index = threads.firstIndex { $0.id == id }
        guard index != nil || (mayInsert && threads.count < 500) else { return }

        // Keep the loaded card's tags and display fields. This read reconciles activity.
        var post = index.map { threads[$0] } ?? channel
        change.apply(to: &post)
        if let latest = channel.latestMessageID {
            if let previous = post.latestMessageID, previous > (change.highestMessageEvent ?? 0) {
                change.highestMessageEvent = previous
            }
            post.latestMessageID = max(latest, latestMessageID ?? 0)
        }
        post.threadReplyCount = channel.threadReplyCount ?? post.threadReplyCount
        post.threadArchived = channel.threadArchived ?? post.threadArchived
        change.latestMessageID = post.latestMessageID
        change.replyCount = post.threadReplyCount
        change.archived = post.threadArchived
        change.pinned = metadata.pinned ?? change.pinned
        rememberForumChange(change, for: id)

        if change.hidesPost {
            removeForumPost(id, at: index)
        } else {
            if let index {
                if threads[index] != post { threads[index] = post }
            } else {
                threads.append(post)
            }
            if let pinned = change.pinned { setForumPin(pinned, for: id) }
        }
    }

    private func rememberForumChange(_ change: ForumPostChange, for id: Snowflake) {
        // Bound state from activity on threads that never enter the loaded pages.
        if forumChanges[id] == nil, forumChanges.count >= 1_000 {
            let loaded = Set(threads.map(\.id))
            let expired = forumChanges.first { !loaded.contains($0.key) && !$0.value.hidesPost }?.key
                ?? forumChanges.keys.first { !loaded.contains($0) }
            if let expired {
                forumChanges.removeValue(forKey: expired)
            }
        }
        forumChanges[id] = change
    }

    private func setForumPin(_ pinned: Bool, for id: Snowflake) {
        guard pinned != pinnedThreadIDs.contains(id) else { return }
        if pinned { pinnedThreadIDs.insert(id) } else { pinnedThreadIDs.remove(id) }
    }

    private func removeForumPost(_ id: Snowflake, at index: Int?) {
        guard let index else { return }
        threads.remove(at: index)
        pinnedThreadIDs.remove(id)
        starterMessages.removeValue(forKey: id)
    }

    func load() async {
        let ticket = generation, requestedKind = kind, requestedCursor = cursor
        let isActiveForum = requestedKind == .active && usesForumPages
        guard !loading, threads.isEmpty || canLoadMore || (isActiveForum && forumOffset == 0) else { return }
        if isActiveForum && forumOffset == nil { return }
        loading = true; error = nil
        defer { if ticket == generation { loading = false } }
        do {
            if isActiveForum, let offset = forumOffset {
                let page = try await service.activeForumPosts(guild: guild, parent: parent, offset: offset)
                try Task.checkCancellation()
                guard ticket == generation else { return }
                let accepted = append(page.threads.compactMap { channel in
                    guard channel.threadKind == .public || channel.threadKind == .announcement else { return nil }
                    var post = channel
                    if let change = forumChanges[post.id] {
                        guard !change.hidesPost else { return nil }
                        change.apply(to: &post)
                    }
                    return post.threadArchived == true ? nil : post
                })
                // Every listed row reports its pin state. A starter is optional on each page.
                for id in accepted {
                    setForumPin(forumChanges[id]?.pinned ?? page.pinnedThreadIDs.contains(id), for: id)
                    if let message = page.starterMessages[id], message.id == id, message.channelID == id,
                       message.guildID == nil || message.guildID == guild {
                        starterMessages[id] = message
                    }
                }
                forumOffset = page.nextOffset.flatMap { $0 > offset ? $0 : nil }
                canLoadMore = forumOffset != nil && threads.count < 500
                if page.nextOffset != nil && forumOffset == nil {
                    paginationNotice = LocalizedString.string("forum.pagination.stalled")
                }
                return
            }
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
            append(entries.map(\.channel))
            let next = requestedKind == .publicArchive ? entries.last?.archiveTimestamp : entries.last.map { String($0.channel.id) }
            let advances = next != nil && next != requestedCursor
            canLoadMore = more && advances && !entries.isEmpty && threads.count < 500
            cursor = next
            if more && !canLoadMore {
                paginationNotice = LocalizedString.string(threads.count >= 500 ? "chat.threads.limit" : "chat.threads.stalled")
            }
        } catch {
            guard ticket == generation else { return }
            if !Task.isCancelled { self.error = ServiceErrorMessage.text(error) }
        }
    }

    @discardableResult
    private func append(_ channels: [Channel]) -> Set<Snowflake> {
        var seen = Set(threads.map(\.id))
        var accepted: Set<Snowflake> = []
        for channel in channels where channel.id != 0 && channel.parentID == parent && channel.guildID == guild {
            if !seen.contains(channel.id) {
                guard threads.count < 500 else { continue }
                seen.insert(channel.id)
                threads.append(channel)
            }
            accepted.insert(channel.id)
        }
        return accepted
    }
}
