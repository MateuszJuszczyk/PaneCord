import Foundation
import PaneCordCore

public struct ForumTag: Identifiable, Sendable, Equatable {
    public var id: UInt64
    public var name: String
    public var moderated: Bool
    public init(id: UInt64, name: String, moderated: Bool = false) {
        self.id = id; self.name = name; self.moderated = moderated
    }
}
/// One tag as the client sends it. `id` is nil for a tag Discord has not created yet,
/// which is how a new tag joins the set.
public struct ForumTagDraft: Sendable, Equatable {
    public var id: UInt64?
    public var name: String
    public var moderated: Bool
    public init(id: UInt64? = nil, name: String, moderated: Bool = false) {
        self.id = id; self.name = name; self.moderated = moderated
    }
}
/// The field rules Discord enforces on a forum tag set, checked before any call.
public enum ForumTagRules {
    public static let maxTags = 20
    public static let maxNameLength = 20

    public enum Failure: Error, Equatable {
        case tooMany
        case nameEmpty
        case nameTooLong
        case duplicateName(String)
        case duplicateID

        public var message: String {
            switch self {
            case .tooMany: LocalizedString.string("forum.tags.tooMany", ForumTagRules.maxTags)
            case .nameEmpty: LocalizedString.string("forum.tags.nameEmpty")
            case .nameTooLong: LocalizedString.string("forum.tags.nameTooLong", ForumTagRules.maxNameLength)
            case .duplicateName(let name): LocalizedString.string("forum.tags.duplicateName", name)
            case .duplicateID: LocalizedString.string("forum.tags.duplicateID")
            }
        }
    }

    /// Trims every name and rejects a set Discord would refuse. The returned drafts carry
    /// the trimmed names, so the caller sends exactly what was validated.
    public static func validate(_ drafts: [ForumTagDraft]) throws -> [ForumTagDraft] {
        guard drafts.count <= maxTags else { throw Failure.tooMany }
        var trimmed: [ForumTagDraft] = []
        var names: Set<String> = []
        var ids: Set<UInt64> = []
        for draft in drafts {
            let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw Failure.nameEmpty }
            guard name.count <= maxNameLength else { throw Failure.nameTooLong }
            guard names.insert(name).inserted else { throw Failure.duplicateName(name) }
            if let id = draft.id {
                guard ids.insert(id).inserted else { throw Failure.duplicateID }
            }
            trimmed.append(ForumTagDraft(id: draft.id, name: name, moderated: draft.moderated))
        }
        return trimmed
    }
}
public struct ForumDetails: Sendable, Equatable {
    public var channel: UInt64
    public var guild: UInt64
    public var requireTag: Bool
    public var tags: [ForumTag]
    public func valid(title: String, content: String, selected: Set<UInt64>) -> Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.unicodeScalars.count <= 100 &&
        !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && content.unicodeScalars.count <= 2000 &&
        selected.count <= 5 && (!requireTag || !selected.isEmpty) &&
        selected.allSatisfy { id in tags.contains { $0.id == id && !$0.moderated } }
    }
}
public protocol ForumClientService: Sendable {
    func forumDetails(guild: UInt64, channel: UInt64) async throws -> ForumDetails
    func createForumPost(parent: Channel, title: String, content: String, tags: Set<UInt64>) async throws -> Channel
    func createForumPost(parent: Channel, title: String, content: String, tags: Set<UInt64>,
                         files: [MessageUpload]) async throws -> Channel
    func setForumPostTags(_ post: Channel, guild: UInt64, tags: Set<UInt64>) async throws -> Channel
    /// Replace a forum channel's whole tag set. Discord has no per-tag route, so a rename,
    /// a reorder, an addition and a deletion are all one call.
    func setForumTags(guild: UInt64, channel: UInt64, tags: [ForumTagDraft]) async throws -> [ForumTag]
}
extension ForumClientService {
    public func createForumPost(parent: Channel, title: String, content: String, tags: Set<UInt64>,
                                files: [MessageUpload]) async throws -> Channel {
        guard files.isEmpty else { throw MessageSearchError.notImplemented }
        return try await createForumPost(parent: parent, title: title, content: content, tags: tags)
    }
    public func setForumPostTags(_ post: Channel, guild: UInt64, tags: Set<UInt64>) async throws -> Channel {
        throw MessageSearchError.notImplemented
    }
    public func setForumTags(guild: UInt64, channel: UInt64, tags: [ForumTagDraft]) async throws -> [ForumTag] {
        throw MessageSearchError.notImplemented
    }
}
extension CoreDiscordClient: ForumClientService {
    public func forumDetails(guild: UInt64, channel: UInt64) async throws -> ForumDetails {
        let d = try await client.forumDetails(guild: guild, channel: channel)
        return ForumDetails(channel: d.channel, guild: d.guild, requireTag: d.requireTag,
                            tags: d.tags.map { ForumTag(id: $0.id, name: $0.name, moderated: $0.moderated) })
    }
    public func createForumPost(parent: Channel, title: String, content: String, tags: Set<UInt64>) async throws -> Channel {
        guard parent.kind == .forum, parent.threadKind == nil else { throw DiscordServiceError.unknownChannel }
        let c = try await client.createForumPost(guild: parent.guildID, channel: parent.id, name: title, content: content, tags: tags.sorted())
        return Channel(id: c.id, guildID: parent.guildID, name: c.name, kind: .text, parentID: parent.id, position: Int(c.position),
                       topic: c.topic, threadKind: .public, threadArchived: c.threadArchived)
    }
    public func createForumPost(parent: Channel, title: String, content: String, tags: Set<UInt64>,
                                files: [MessageUpload]) async throws -> Channel {
        guard parent.kind == .forum, parent.threadKind == nil, files.count <= 10 else {
            throw DiscordServiceError.unknownChannel
        }
        let uploads = files.map { UploadFile(filename: $0.filename, bytes: $0.data) }
        let c = try await client.createForumPostWithAttachments(
            guild: parent.guildID, channel: parent.id, name: title, content: content,
            tags: tags.sorted(), files: uploads)
        return Channel(id: c.id, guildID: parent.guildID, name: c.name, kind: .text, parentID: parent.id,
                       position: Int(c.position), topic: c.topic, threadKind: .public,
                       threadArchived: c.threadArchived, appliedTags: c.appliedTags)
    }
    public func setForumPostTags(_ post: Channel, guild: UInt64, tags: Set<UInt64>) async throws -> Channel {
        guard post.id != 0, post.threadKind == .public, tags.count <= 5 else { throw DiscordServiceError.unknownChannel }
        let c = try await client.setForumPostTags(guild: guild, channel: post.id, tags: tags.sorted())
        return Channel(id: c.id, guildID: guild, name: c.name, kind: .text, parentID: c.parentId ?? post.parentID,
                       position: Int(c.position), topic: c.topic, threadKind: .public,
                       threadArchived: c.threadArchived, appliedTags: c.appliedTags)
    }
    public func setForumTags(guild: UInt64, channel: UInt64, tags: [ForumTagDraft]) async throws -> [ForumTag] {
        guard guild != 0, channel != 0 else { throw DiscordServiceError.unknownChannel }
        let drafts = try ForumTagRules.validate(tags)
        let views = try await client.setForumTags(
            guild: guild, channel: channel,
            tags: drafts.map { ForumTagInput(id: $0.id, name: $0.name, moderated: $0.moderated) })
        return views.map { ForumTag(id: $0.id, name: $0.name, moderated: $0.moderated) }
    }
}
