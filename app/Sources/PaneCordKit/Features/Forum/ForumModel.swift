import Foundation
import Observation

@MainActor @Observable final class ForumModel {
    let parent: Channel
    let list: ThreadListModel
    private let service: any DiscordClientService
    private var ticket = UUID()
    private var loadTicket = UUID()
    private(set) var details: ForumDetails?
    private(set) var error: String?
    private(set) var loading = false
    private(set) var creating = false
    private(set) var created: Channel?
    private(set) var filter = ForumTagFilter()
    /// The posts the tag filter lets through. `list.threads` stays the full page.
    var visibleThreads: [Channel] { filter.apply(list.threads) }
    var isFiltering: Bool { filter.isActive }
    func toggleTag(_ tag: Snowflake) { filter.toggle(tag) }
    func clearTags() { filter.clear() }
    init(parent: Channel, service: any DiscordClientService) {
        self.parent = parent; self.service = service
        list = ThreadListModel(service: service, guild: parent.guildID, parent: parent.id)
    }
    func load(_ kind: ThreadListKind) async {
        let id = ticket, loadID = UUID()
        loadTicket = loadID
        loading = true; error = nil
        do {
            guard let forums = service as? any ForumClientService else { throw DiscordServiceError.unknownChannel }
            let d = try await forums.forumDetails(guild: parent.guildID, channel: parent.id)
            try Task.checkCancellation()
            guard ticket == id, loadTicket == loadID else { return }
            guard d.channel == parent.id, d.guild == parent.guildID else { throw DiscordServiceError.unknownChannel }
            details = d
            filter.prune(available: d.tags)
            await list.reload(kind)
        } catch {
            guard ticket == id, loadTicket == loadID else { return }
            if !Task.isCancelled { self.error = ServiceErrorMessage.text(error) }
        }
        if ticket == id, loadTicket == loadID { loading = false }
    }
    func create(title: String, content: String, tags: Set<UInt64>, files: [MessageUpload] = []) async {
        guard !creating, created == nil, let details,
              files.isEmpty
                ? details.valid(title: title, content: content, selected: tags)
                : (details.valid(title: title, content: content.isEmpty ? "x" : content, selected: tags) && files.count <= 10),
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
            await list.reload(.active)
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
              tags.allSatisfy({ id in details.tags.contains { $0.id == id && !$0.moderated } }),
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
            list.replace(updated)
            return true
        } catch {
            guard ticket == id else { return false }
            if !Task.isCancelled { self.error = ServiceErrorMessage.text(error) }
            return false
        }
    }
    func cancel() { ticket = UUID(); loading = false; creating = false; list.cancel() }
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
