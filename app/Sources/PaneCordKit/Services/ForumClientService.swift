import Foundation
import PaneCordCore

public struct ForumTag: Identifiable, Sendable, Equatable {
    public var id: UInt64
    public var name: String
    public var moderated: Bool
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
}
