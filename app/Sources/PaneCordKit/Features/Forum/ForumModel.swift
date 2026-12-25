import Foundation
import Observation

@MainActor @Observable final class ForumModel {
    private struct PostRefresh {
        let threadID: Snowflake
        var mayInsert: Bool
        var confirmsVisibility = false
        var latestMessageID: Snowflake?
    }

    let parent: Channel
    let list: ThreadListModel
    let service: any DiscordClientService
    private var ticket = UUID()
    private var loadTicket = UUID()
    @ObservationIgnored private var receivesActivity = false
    @ObservationIgnored private var activityTask: Task<Void, Never>?
    @ObservationIgnored private var pendingRefreshes: [PostRefresh] = []
    @ObservationIgnored private var currentRefresh: PostRefresh?
    @ObservationIgnored private var deferredReconciliations: [Snowflake: PostRefresh] = [:]
    private(set) var details: ForumDetails?
    private(set) var canModerateTags = false
    /// Manage Threads in this channel, overwrites included: enough to retag any post.
    private(set) var canRetagAnyPost = false
    var error: String?
    private(set) var loading = false
    private(set) var creating = false
    private(set) var created: Channel?
    private(set) var filter = ForumTagFilter()
    /// Own thread-member flags per post, learnt from the answers to notification changes.
    var threadFlags: [Snowflake: UInt64] = [:]
    /// Posts with a moderation call in flight, so a menu cannot fire the same one twice.
    var moderating: Set<Snowflake> = []
    /// Active posts are grouped by pin state, then ordered by recent activity.
    /// Archive pages retain the server's order.
    var visibleThreads: [Channel] {
        let posts = filter.apply(list.threads)
        guard list.kind == .active else { return posts }
        let pinned = list.pinnedThreadIDs
        return posts.sorted { first, second in
            let firstPinned = pinned.contains(first.id)
            let secondPinned = pinned.contains(second.id)
            if firstPinned != secondPinned { return firstPinned }
            let firstActivity = max(first.id, first.latestMessageID ?? first.id)
            let secondActivity = max(second.id, second.latestMessageID ?? second.id)
            return (firstActivity, first.id) > (secondActivity, second.id)
        }
    }
    var isFiltering: Bool { filter.isActive }
    func toggleTag(_ tag: Snowflake) { filter.toggle(tag) }
    func clearTags() { filter.clear() }
    init(parent: Channel, service: any DiscordClientService) {
        self.parent = parent; self.service = service
        list = ThreadListModel(service: service, guild: parent.guildID, parent: parent.id, usesForumPages: true)
    }
    func load(_ kind: ThreadListKind) async {
        let id = ticket, loadID = UUID()
        loadTicket = loadID
        loading = true; error = nil
        let preserveActivity = receivesActivity && list.kind == .active && kind == .active
        if preserveActivity { deferActivityReads() } else { cancelActivityReads() }
        receivesActivity = kind == .active
        list.reset(kind, preservingForumChanges: preserveActivity)
        do {
            guard let forums = service as? any ForumClientService else { throw DiscordServiceError.unknownChannel }
            let d = try await forums.forumDetails(guild: parent.guildID, channel: parent.id)
            try Task.checkCancellation()
            guard ticket == id, loadTicket == loadID else { return }
            guard d.channel == parent.id, d.guild == parent.guildID else { throw DiscordServiceError.unknownChannel }
            let moderator = await service.canApplyModeratorTags(channel: parent.id)
            guard ticket == id, loadTicket == loadID else { return }
            let retagsAny = await service.channelPermission(channel: parent.id, flag: .manageThreads) == .allowed
            guard ticket == id, loadTicket == loadID else { return }
            canModerateTags = moderator
            canRetagAnyPost = retagsAny
            details = d
            filter.prune(available: d.tags)
            await list.load()
            guard ticket == id, loadTicket == loadID else { return }
            reconcileLoadedPosts()
        } catch {
            guard ticket == id, loadTicket == loadID else { return }
            if !Task.isCancelled { self.error = ServiceErrorMessage.text(error) }
        }
        if ticket == id, loadTicket == loadID { loading = false }
    }

    func receiveActivity(_ activity: ForumActivity, resuming: Bool = false) {
        let threadID = activity.threadID
        guard receivesActivity, list.kind == .active, activity.guildID == parent.guildID,
              activity.forumID == parent.id, threadID != 0, threadID != parent.id else { return }

        let restoresAccess = activity.visible == true && list.isVisibilityRevoked(threadID)
        let advancesActivity = list.applyForumActivity(activity)
        let reading = currentRefresh?.threadID == threadID ? currentRefresh : nil
        let pendingIndex = pendingRefreshes.firstIndex { $0.threadID == threadID }
        let deferred = deferredReconciliations[threadID]
        if list.isHiddenForumPost(threadID), !restoresAccess {
            if activity.visible == false || activity.removed || activity.archived == true {
                deferredReconciliations.removeValue(forKey: threadID)
                pendingRefreshes.removeAll { $0.threadID == threadID }
                if reading != nil { currentRefresh = nil }
                return
            }
            let confirming = pendingIndex.map { pendingRefreshes[$0] } ?? reading ?? deferred
            guard confirming?.confirmsVisibility == true, activity.needsRefresh else { return }
        }
        // Message creates have a unique ID, so a replay cannot move a card or repeat its read.
        if activity.latestMessageID != nil, !advancesActivity, !activity.mayInsert, !restoresAccess,
           activity.replyCount == nil, activity.pinned == nil, activity.archived == nil { return }

        let loaded = list.threads.contains { $0.id == threadID }
        guard pendingIndex != nil || reading != nil || deferred != nil ||
              activity.mayInsert || restoresAccess ||
              (activity.needsRefresh && (loaded || activity.latestMessageID == nil)),
              let forums = service as? any ForumClientService else { return }

        var request = pendingIndex.map { pendingRefreshes[$0] } ?? reading ?? deferred ??
            PostRefresh(threadID: threadID, mayInsert: false, latestMessageID: nil)
        request.mayInsert = request.mayInsert || activity.mayInsert || restoresAccess
        request.confirmsVisibility = request.confirmsVisibility || restoresAccess
        if advancesActivity, let latest = activity.latestMessageID {
            request.latestMessageID = max(latest, request.latestMessageID ?? 0)
        } else if !resuming && activity.needsRefresh && activity.latestMessageID == nil {
            // A deletion can make the latest message older than a preceding create.
            request.latestMessageID = nil
        }
        if pendingIndex == nil, reading == nil,
           (!loaded && !request.mayInsert) || (deferred?.confirmsVisibility == true && !resuming && (loading || list.loading)) {
            if deferred != nil || deferredReconciliations.count < 64 { deferredReconciliations[threadID] = request }
            return
        }
        deferredReconciliations.removeValue(forKey: threadID)
        if reading != nil { currentRefresh = nil }
        if let pendingIndex {
            pendingRefreshes[pendingIndex] = request
        } else if pendingRefreshes.count < 64 {
            pendingRefreshes.append(request)
        } else if reading != nil {
            pendingRefreshes[pendingRefreshes.count - 1] = request
        }

        guard activityTask == nil else { return }
        activityTask = Task { [weak self, guild = parent.guildID, forum = parent.id] in
            while self?.pendingRefreshes.isEmpty == false {
                // Coalesce bursts and pace reads across distinct threads as well.
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled else { return }
                guard let request = self?.nextActivityRead() else { break }
                let metadata = try? await forums.forumPost(guild: guild, parent: forum, thread: request.threadID)
                guard !Task.isCancelled else { return }
                self?.finishActivityRead(request, metadata: metadata)
            }
            self?.activityTask = nil
        }
    }

    private func nextActivityRead() -> PostRefresh? {
        guard !pendingRefreshes.isEmpty else { return nil }
        let request = pendingRefreshes.removeFirst()
        currentRefresh = request
        return request
    }

    private func finishActivityRead(_ request: PostRefresh, metadata: ForumPostMetadata?) {
        guard currentRefresh?.threadID == request.threadID else { return }
        currentRefresh = nil
        guard let metadata, metadata.channel.id == request.threadID else { return }
        list.mergeForumPost(metadata, mayInsert: request.mayInsert, latestMessageID: request.latestMessageID,
                            confirmsVisibility: request.confirmsVisibility)
    }

    private func cancelActivityReads() {
        activityTask?.cancel()
        activityTask = nil
        pendingRefreshes.removeAll()
        deferredReconciliations.removeAll()
        currentRefresh = nil
    }

    func loadMore(in kind: ThreadListKind) async {
        guard !loading, !creating, list.kind == kind, list.canLoadMore else { return }
        let loadID = loadTicket, id = ticket
        await list.load()
        guard loadTicket == loadID, ticket == id, !loading else { return }
        reconcileLoadedPosts()
    }

    private func deferActivityReads() {
        let interrupted = pendingRefreshes + (currentRefresh.map { [$0] } ?? [])
        let deferred = deferredReconciliations
        cancelActivityReads()
        deferredReconciliations = deferred
        for request in interrupted {
            deferredReconciliations[request.threadID] = request
        }
    }

    private func reconcileLoadedPosts() {
        let loaded = Set(list.threads.map(\.id))
        for request in Array(deferredReconciliations.values)
        where loaded.contains(request.threadID) || request.mayInsert {
            receiveActivity(ForumActivity(
                guildID: parent.guildID, forumID: parent.id, threadID: request.threadID,
                visible: request.confirmsVisibility ? true : nil, mayInsert: request.mayInsert
            ), resuming: true)
        }
    }

    func create(title: String, content: String, tags: Set<UInt64>, files: [MessageUpload] = []) async {
        guard !creating, created == nil, let details,
              files.isEmpty
                ? details.valid(title: title, content: content, selected: tags, moderator: canModerateTags)
                : (details.valid(title: title, content: content.isEmpty ? "x" : content, selected: tags,
                                 moderator: canModerateTags) && files.count <= 10),
              let forums = service as? any ForumClientService else { return }
        let id = ticket
        creating = true; error = nil
        do {
            let post = try await forums.createForumPost(parent: parent, title: title, content: content,
                                                        tags: tags, files: files)
            try Task.checkCancellation()
            guard ticket == id else { return }
            guard post.id != 0, post.parentID == parent.id, post.guildID == parent.guildID, post.threadKind == .public else { throw DiscordServiceError.unknownChannel }
            created = post
            if list.kind == .active {
                deferActivityReads()
                let loadID = UUID()
                loadTicket = loadID
                await list.reload(.active, preservingForumChanges: true)
                guard ticket == id, loadTicket == loadID else {
                    if ticket == id { creating = false }
                    return
                }
                reconcileLoadedPosts()
            }
        } catch {
            guard ticket == id else { return }
            if !Task.isCancelled { self.error = ServiceErrorMessage.text(error) + " Check the post list before trying again; the request may have succeeded." }
        }
        if ticket == id { creating = false }
    }
    func newDraft() { guard !creating else { return }; created = nil; error = nil }
    /// Replaces a post's tags. Returns true when the service confirmed the change,
    /// so the sheet can close only on success.
    func setTags(_ post: Channel, tags: Set<UInt64>) async -> Bool {
        guard !creating, let details, tags.count <= 5,
              details.allowsTags(tags, applied: post.appliedTags, moderator: canModerateTags),
              let forums = service as? any ForumClientService else { return false }
        let id = ticket
        creating = true; error = nil
        defer { if ticket == id { creating = false } }
        do {
            let updated = try await forums.setForumPostTags(post, guild: parent.guildID, tags: tags)
            try Task.checkCancellation()
            guard ticket == id else { return false }
            guard updated.id == post.id, updated.appliedTags.sorted() == tags.sorted() else {
                throw DiscordServiceError.unknownChannel
            }
            if var listed = list.threads.first(where: { $0.id == post.id }) {
                listed.appliedTags = updated.appliedTags
                list.replace(listed)
            }
            return true
        } catch {
            guard ticket == id else { return false }
            if !Task.isCancelled { self.error = ServiceErrorMessage.text(error) }
            return false
        }
    }
    func cancel() {
        ticket = UUID(); loading = false; creating = false
        receivesActivity = false
        cancelActivityReads()
        list.cancel()
    }
    /// Replaces the channel's whole tag set. Discord has no per-tag route, so a rename, a
    /// reorder, an addition and a deletion are all one call. Returns true when the service
    /// confirmed the change, so the sheet can close only on success.
    func replaceTags(_ drafts: [ForumTagDraft]) async -> Bool {
        guard !creating, let details, let forums = service as? any ForumClientService else { return false }
        let id = ticket
        creating = true; error = nil
        defer { if ticket == id { creating = false } }
        do {
            let written = try await forums.setForumTags(guild: parent.guildID, channel: parent.id,
                                                        tags: drafts)
            try Task.checkCancellation()
            guard ticket == id else { return false }
            self.details = ForumDetails(channel: details.channel, guild: details.guild,
                                        requireTag: details.requireTag, tags: written)
            filter.prune(available: written)
            return true
        } catch {
            guard ticket == id else { return false }
            if !Task.isCancelled { self.error = ServiceErrorMessage.text(error) }
            return false
        }
    }
}
