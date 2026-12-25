import Foundation
import PaneCordCore

public struct ForumTag: Identifiable, Sendable, Equatable {
    public var id: UInt64
    public var name: String
    public var moderated: Bool
    /// A custom emoji, when the tag carries one. Discord allows an emoji id or a unicode emoji
    /// name, never both.
    public var emojiID: UInt64?
    public var emojiName: String?
    public init(id: UInt64, name: String, moderated: Bool = false,
                emojiID: UInt64? = nil, emojiName: String? = nil) {
        self.id = id; self.name = name; self.moderated = moderated
        self.emojiID = emojiID; self.emojiName = emojiName
    }

    /// The emoji as the tag chip shows it: the unicode glyph, or the custom emoji's CDN URL.
    public var emoji: ForumTagEmoji? {
        if let emojiID { return .custom(emojiID) }
        if let emojiName, !emojiName.isEmpty { return .unicode(emojiName) }
        return nil
    }
}
/// The emoji a forum tag carries. Discord allows one form or the other, never both.
public enum ForumTagEmoji: Equatable, Sendable {
    case custom(UInt64)
    case unicode(String)

    /// The custom emoji's image URL, or nil for a unicode emoji, which needs no image.
    public var imageURL: URL? {
        guard case .custom(let id) = self else { return nil }
        return URL(string: "https://cdn.discordapp.com/emojis/\(id).png?size=32")
    }

    /// The text a tag row shows in its emoji field, so reopening the manager round-trips.
    public var fieldText: String {
        switch self {
        case .custom(let id): String(id)
        case .unicode(let name): name
        }
    }
}
/// One tag as the client sends it. `id` is nil for a tag Discord has not created yet,
/// which is how a new tag joins the set.
public struct ForumTagDraft: Sendable, Equatable {
    public var id: UInt64?
    public var name: String
    public var moderated: Bool
    public var emojiID: UInt64?
    public var emojiName: String?
    public init(id: UInt64? = nil, name: String, moderated: Bool = false,
                emojiID: UInt64? = nil, emojiName: String? = nil) {
        self.id = id; self.name = name; self.moderated = moderated
        self.emojiID = emojiID; self.emojiName = emojiName
    }

    public var emoji: ForumTagEmoji? {
        if let emojiID { return .custom(emojiID) }
        if let emojiName, !emojiName.isEmpty { return .unicode(emojiName) }
        return nil
    }
}
/// The field rules Discord enforces on a forum tag set, checked before any call.
/// Reordering for the tag sheet. Discord has no per-tag route, so the order of the array
/// the client sends is the order the tags appear in.
public enum ForumTagOrder {
    /// Moves the element at `from` to `to`. An index outside the list leaves it unchanged
    /// rather than trapping, so a stale row cannot crash the sheet.
    public static func move<T>(_ items: [T], from: Int, to: Int) -> [T] {
        guard items.indices.contains(from), items.indices.contains(to), from != to else {
            return items
        }
        var copy = items
        let element = copy.remove(at: from)
        copy.insert(element, at: to)
        return copy
    }
    /// Moves the element whose id is `id` to `to`. A drag carries an id rather than an
    /// index, so a row that was deleted or reordered mid-drag cannot move the wrong element.
    /// An unknown id or an out-of-range target leaves the list unchanged.
    public static func move<T: Identifiable>(_ items: [T], id: T.ID, to: Int) -> [T] {
        guard let from = items.firstIndex(where: { $0.id == id }) else { return items }
        return move(items, from: from, to: to)
    }
    /// Whether the row at `index` has a neighbour in that direction.
    public static func canMove(_ index: Int, in count: Int, up: Bool) -> Bool {
        guard index >= 0, index < count else { return false }
        return up ? index > 0 : index < count - 1
    }
}

public enum ForumTagRules {
    public static let maxTags = 20
    public static let maxNameLength = 20
    public static let maxEmojiNameLength = 32

    public enum Failure: Error, Equatable {
        case tooMany
        case nameEmpty
        case nameTooLong
        case duplicateName(String)
        case duplicateID
        case bothEmojiForms(String)
        case emojiNameTooLong
        case emojiIDZero

        public var message: String {
            switch self {
            case .tooMany: LocalizedString.string("forum.tags.tooMany", ForumTagRules.maxTags)
            case .nameEmpty: LocalizedString.string("forum.tags.nameEmpty")
            case .nameTooLong: LocalizedString.string("forum.tags.nameTooLong", ForumTagRules.maxNameLength)
            case .duplicateName(let name): LocalizedString.string("forum.tags.duplicateName", name)
            case .duplicateID: LocalizedString.string("forum.tags.duplicateID")
            case .bothEmojiForms(let name): LocalizedString.string("forum.tags.bothEmojiForms", name)
            case .emojiNameTooLong: LocalizedString.string("forum.tags.emojiNameTooLong", ForumTagRules.maxEmojiNameLength)
            case .emojiIDZero: LocalizedString.string("forum.tags.emojiIDZero")
            }
        }
    }

    /// Reads a tag row's emoji field. Empty is no emoji; all digits is a custom emoji id;
    /// anything else is a unicode emoji. A zero id is refused rather than sent.
    public static func parseEmoji(_ text: String) throws -> ForumTagEmoji? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.allSatisfy(\.isASCII) && trimmed.allSatisfy(\.isNumber) {
            guard let id = UInt64(trimmed), id != 0 else { throw Failure.emojiIDZero }
            return .custom(id)
        }
        guard trimmed.count <= maxEmojiNameLength else { throw Failure.emojiNameTooLong }
        return .unicode(trimmed)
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
            if draft.emojiID != nil && draft.emojiName != nil {
                throw Failure.bothEmojiForms(name)
            }
            if draft.emojiID == 0 { throw Failure.emojiIDZero }
            var emojiName: String?
            if let raw = draft.emojiName {
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty else { throw Failure.emojiNameTooLong }
                guard value.count <= maxEmojiNameLength else { throw Failure.emojiNameTooLong }
                emojiName = value
            }
            trimmed.append(ForumTagDraft(id: draft.id, name: name, moderated: draft.moderated,
                                         emojiID: draft.emojiID, emojiName: emojiName))
        }
        return trimmed
    }
}
public struct ForumDetails: Sendable, Equatable {
    public var channel: UInt64
    public var guild: UInt64
    public var requireTag: Bool
    public var tags: [ForumTag]
    public func valid(title: String, content: String, selected: Set<UInt64>, moderator: Bool = false) -> Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.unicodeScalars.count <= 100 &&
        !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && content.unicodeScalars.count <= 2000 &&
        selected.count <= 5 && (!requireTag || !selected.isEmpty) &&
        allowsTags(selected, moderator: moderator)
    }
    /// Every selected tag must exist. Without moderation rights the moderator-only tags must
    /// stay exactly as they already are on the post. The core applies the same rule.
    public func allowsTags(_ selected: Set<UInt64>, applied: [UInt64] = [], moderator: Bool) -> Bool {
        selected.allSatisfy { id in tags.contains { $0.id == id } } &&
        (moderator || tags.allSatisfy { !$0.moderated || selected.contains($0.id) == applied.contains($0.id) })
    }
}
struct ForumActivity: Sendable {
    let guildID: Snowflake
    let forumID: Snowflake
    let threadID: Snowflake
    var latestMessageID: Snowflake?
    var replyCount: UInt64?
    var pinned: Bool?
    var archived: Bool?
    var removed = false
    var visible: Bool?
    var mayInsert = false
    var needsRefresh = false
}

public struct ForumPostMetadata: Sendable {
    public let channel: Channel
    public let pinned: Bool?

    public init(channel: Channel, pinned: Bool?) {
        self.channel = channel
        self.pinned = pinned
    }
}

public protocol ForumClientService: Sendable {
    func forumDetails(guild: UInt64, channel: UInt64) async throws -> ForumDetails
    func forumPost(guild: Snowflake, parent: Snowflake, thread: Snowflake) async throws -> ForumPostMetadata
    func createForumPost(parent: Channel, title: String, content: String, tags: Set<UInt64>) async throws -> Channel
    func createForumPost(parent: Channel, title: String, content: String, tags: Set<UInt64>,
                         files: [MessageUpload]) async throws -> Channel
    func setForumPostTags(_ post: Channel, guild: UInt64, tags: Set<UInt64>) async throws -> Channel
    /// Replace a forum channel's whole tag set. Discord has no per-tag route, so a rename,
    /// a reorder, an addition and a deletion are all one call.
    func setForumTags(guild: UInt64, channel: UInt64, tags: [ForumTagDraft]) async throws -> [ForumTag]
}
extension DiscordClientService {
    /// Moderator-only tags need Manage Threads or Manage Channels in the parent channel.
    /// An incomplete projection reads as no.
    func canApplyModeratorTags(channel: Snowflake) async -> Bool {
        if await channelPermission(channel: channel, flag: .manageThreads) == .allowed { return true }
        return await channelPermission(channel: channel, flag: .manageChannels) == .allowed
    }
}
extension ForumClientService {
    public func forumPost(guild: Snowflake, parent: Snowflake, thread: Snowflake) async throws -> ForumPostMetadata {
        throw MessageSearchError.notImplemented
    }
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
                            tags: d.tags.map { ForumTag(id: $0.id, name: $0.name, moderated: $0.moderated,
                                             emojiID: $0.emojiId, emojiName: $0.emojiName) })
    }
    public func forumPost(guild: Snowflake, parent: Snowflake, thread: Snowflake) async throws -> ForumPostMetadata {
        let post = try await client.forumPost(guild: guild, parent: parent, thread: thread)
        return ForumPostMetadata(channel: Self.listedThread(post.channel, guild: guild), pinned: post.pinned)
    }
    public func createForumPost(parent: Channel, title: String, content: String, tags: Set<UInt64>) async throws -> Channel {
        guard parent.kind.holdsPosts, parent.threadKind == nil else { throw DiscordServiceError.unknownChannel }
        let c = try await client.createForumPost(guild: parent.guildID, channel: parent.id, name: title, content: content, tags: tags.sorted())
        return Self.forumPost(c, guild: parent.guildID, parent: parent.id)
    }
    public func createForumPost(parent: Channel, title: String, content: String, tags: Set<UInt64>,
                                files: [MessageUpload]) async throws -> Channel {
        guard parent.kind.holdsPosts, parent.threadKind == nil, files.count <= 10 else {
            throw DiscordServiceError.unknownChannel
        }
        let uploads = files.map { UploadFile(filename: $0.filename, bytes: $0.data) }
        let c = try await client.createForumPostWithAttachments(
            guild: parent.guildID, channel: parent.id, name: title, content: content,
            tags: tags.sorted(), files: uploads)
        return Self.forumPost(c, guild: parent.guildID, parent: parent.id)
    }
    public func setForumPostTags(_ post: Channel, guild: UInt64, tags: Set<UInt64>) async throws -> Channel {
        guard post.id != 0, post.threadKind == .public, tags.count <= 5 else { throw DiscordServiceError.unknownChannel }
        let c = try await client.setForumPostTags(guild: guild, channel: post.id, tags: tags.sorted())
        return Self.forumPost(c, guild: guild, parent: c.parentId ?? post.parentID)
    }
    private nonisolated static func forumPost(_ c: AccountChannel, guild: UInt64, parent: UInt64?) -> Channel {
        var post = Channel(id: c.id, guildID: guild, name: c.name, kind: .text, parentID: parent,
                           position: Int(c.position), topic: c.topic, threadKind: .public,
                           threadArchived: c.threadArchived, appliedTags: c.appliedTags)
        post.latestMessageID = c.lastMessageId
        post.threadReplyCount = c.messageCount
        return post
    }
    public func setForumTags(guild: UInt64, channel: UInt64, tags: [ForumTagDraft]) async throws -> [ForumTag] {
        guard guild != 0, channel != 0 else { throw DiscordServiceError.unknownChannel }
        let drafts = try ForumTagRules.validate(tags)
        let views = try await client.setForumTags(
            guild: guild, channel: channel,
            tags: drafts.map { ForumTagInput(id: $0.id, name: $0.name, moderated: $0.moderated,
                                                emojiId: $0.emojiID, emojiName: $0.emojiName) })
        return views.map { ForumTag(id: $0.id, name: $0.name, moderated: $0.moderated,
                                  emojiID: $0.emojiId, emojiName: $0.emojiName) }
    }
}
