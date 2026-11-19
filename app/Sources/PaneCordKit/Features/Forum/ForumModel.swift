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
    func create(title: String, content: String, tags: Set<UInt64>) async {
        guard !creating, created == nil, let details, details.valid(title: title, content: content, selected: tags),
              let forums = service as? any ForumClientService else { return }
        let id = ticket
        creating = true; error = nil
        do {
            let post = try await forums.createForumPost(parent: parent, title: title, content: content, tags: tags)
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
    func cancel() { ticket = UUID(); loading = false; creating = false; list.cancel() }
}
