import Foundation

/// Discord snowflake. Upper 42 bits are milliseconds since the Discord epoch.
public typealias Snowflake = UInt64

public enum SnowflakeCodec {
    public static let discordEpochMs: UInt64 = 1_420_070_400_000

    public static func make(date: Date, sequence: UInt64 = 0) -> Snowflake {
        let ms = UInt64(max(0, date.timeIntervalSince1970 * 1000)) - discordEpochMs
        return (ms << 22) | (sequence & 0x3F_FFFF)
    }

    public static func date(of id: Snowflake) -> Date {
        Date(timeIntervalSince1970: Double((id >> 22) + discordEpochMs) / 1000)
    }
}

public enum PresenceStatus: String, Sendable, CaseIterable, Codable {
    case online, idle, dnd, offline, unknown
}

public struct User: Identifiable, Hashable, Sendable {
    public let id: Snowflake
    public var username: String
    public var displayName: String
    /// Avatar placeholder hue (0...1). Real avatars arrive via the media pipeline (D10).
    public var avatarHue: Double
    public var status: PresenceStatus
    public var isBot: Bool
    public var avatarURL: URL?
    public var activities: [String]

    public init(id: Snowflake, username: String, displayName: String, avatarHue: Double, status: PresenceStatus = .online, isBot: Bool = false, avatarURL: URL? = nil, activities: [String] = []) {
        self.id = id; self.username = username; self.displayName = displayName
        self.avatarHue = avatarHue; self.status = status; self.isBot = isBot; self.avatarURL = avatarURL; self.activities = activities
    }

    public var initials: String {
        let parts = displayName.split(separator: " ")
        let letters = parts.prefix(2).compactMap(\.first)
        return String(letters.isEmpty ? Array(username.prefix(1)) : letters).uppercased()
    }
}

public struct Role: Identifiable, Hashable, Sendable {
    public let id: Snowflake
    public var name: String
    /// 0xRRGGBB, nil = default color.
    public var color: UInt32?
    public var position: Int
    public var isHoisted: Bool
    public init(id: Snowflake, name: String, color: UInt32?, position: Int, isHoisted: Bool) {
        self.id = id; self.name = name; self.color = color; self.position = position; self.isHoisted = isHoisted
    }
}

public struct Member: Identifiable, Hashable, Sendable {
    public var id: Snowflake { user.id }
    public var user: User
    public var nickname: String?
    /// Sorted by position, highest first.
    public var roles: [Role]
    public init(user: User, nickname: String? = nil, roles: [Role]) {
        self.user = user; self.nickname = nickname; self.roles = roles.sorted { $0.position > $1.position }
    }
    public var displayName: String { nickname ?? user.displayName }
    public var colorRole: Role? { roles.first { $0.color != nil } }
    public var hoistRole: Role? { roles.first { $0.isHoisted } }
}

public struct Guild: Identifiable, Hashable, Sendable {
    public let id: Snowflake
    public var name: String
    public var iconHue: Double
    public var iconURL: URL?
    public var iconSymbol: String?
    public var hasUnread: Bool
    public var mentionCount: Int
    public init(id: Snowflake, name: String, iconHue: Double, iconSymbol: String? = nil, hasUnread: Bool = false, mentionCount: Int = 0, iconURL: URL? = nil) {
        self.iconURL = iconURL
        self.id = id; self.name = name; self.iconHue = iconHue; self.iconSymbol = iconSymbol
        self.hasUnread = hasUnread; self.mentionCount = mentionCount
    }
    public var initials: String {
        let words = name.split(separator: " ").filter { $0.first?.isLetter ?? false }
        return String(words.prefix(3).compactMap(\.first))
    }
}

public struct GuildFolder: Identifiable, Hashable, Sendable {
    public let id: Snowflake
    public var name: String
    public var hue: Double
    public var color: UInt32?
    public var guilds: [Guild]
    public init(id: Snowflake, name: String, hue: Double, guilds: [Guild], color: UInt32? = nil) {
        self.color = color
        self.id = id; self.name = name; self.hue = hue; self.guilds = guilds
    }
    public var hasUnread: Bool { guilds.contains { $0.hasUnread } }
    public var mentionCount: Int { guilds.reduce(0) { $0 + $1.mentionCount } }
}

/// One entry of the guild rail, in user order.
public enum GuildNode: Identifiable, Hashable, Sendable {
    case guild(Guild)
    case folder(GuildFolder)
    public var id: Snowflake {
        switch self { case .guild(let g): g.id; case .folder(let f): f.id }
    }
    public var allGuilds: [Guild] {
        switch self { case .guild(let g): [g]; case .folder(let f): f.guilds }
    }
}

public enum ChannelKind: String, Sendable, Hashable, Codable {
    case category, text, announcement, forum, voice
    public var isMessageable: Bool { self == .text || self == .announcement }
}

public struct Channel: Identifiable, Hashable, Sendable {
    public let id: Snowflake
    public var guildID: Snowflake
    public var name: String
    public var kind: ChannelKind
    public var parentID: Snowflake?
    public var position: Int
    public var topic: String?
    public var hasUnread: Bool
    public var mentionCount: Int
    public var isNSFW: Bool
    public init(id: Snowflake, guildID: Snowflake, name: String, kind: ChannelKind, parentID: Snowflake? = nil, position: Int, topic: String? = nil, hasUnread: Bool = false, mentionCount: Int = 0, isNSFW: Bool = false) {
        self.id = id; self.guildID = guildID; self.name = name; self.kind = kind; self.parentID = parentID
        self.position = position; self.topic = topic; self.hasUnread = hasUnread; self.mentionCount = mentionCount; self.isNSFW = isNSFW
    }
}

/// DM or group DM.
public struct PrivateChannel: Identifiable, Hashable, Sendable {
    public let id: Snowflake
    public var recipients: [User]
    public var name: String?
    public var hasUnread: Bool
    public var mentionCount: Int
    public init(id: Snowflake, recipients: [User], name: String? = nil, hasUnread: Bool = false, mentionCount: Int = 0) {
        self.id = id; self.recipients = recipients; self.name = name; self.hasUnread = hasUnread; self.mentionCount = mentionCount
    }
    public var isGroup: Bool { recipients.count > 1 }
    public var displayName: String { name ?? recipients.map(\.displayName).joined(separator: ", ") }
}

public struct Reaction: Hashable, Sendable {
    public var emoji: String
    public var count: Int
    public var me: Bool
    public init(emoji: String, count: Int, me: Bool) { self.emoji = emoji; self.count = count; self.me = me }
}

public struct Attachment: Identifiable, Hashable, Sendable {
    public let id: Snowflake
    public var filename: String
    public var width: Int?
    public var height: Int?
    public var placeholderHue: Double
    public init(id: Snowflake, filename: String, width: Int?, height: Int?, placeholderHue: Double) {
        self.id = id; self.filename = filename; self.width = width; self.height = height; self.placeholderHue = placeholderHue
    }
    public var isImage: Bool { width != nil && height != nil }
}

public struct ReplyPreview: Hashable, Sendable {
    public var messageID: Snowflake
    public var author: User
    public var excerpt: String
    public init(messageID: Snowflake, author: User, excerpt: String) { self.messageID = messageID; self.author = author; self.excerpt = excerpt }
}

public enum DeliveryState: Hashable, Sendable { case sent, sending, failed }

public struct Message: Identifiable, Hashable, Sendable {
    public let id: Snowflake
    public var channelID: Snowflake
    public var author: User
    /// Raw Discord markdown; mentions use `<@id>`.
    public var content: String
    public var timestamp: Date
    public var editedAt: Date?
    public var reply: ReplyPreview?
    public var reactions: [Reaction]
    public var attachments: [Attachment]
    public var mentions: [User]
    public var mentionsMe: Bool
    public var nonce: String?
    public var delivery: DeliveryState

    public init(id: Snowflake, channelID: Snowflake, author: User, content: String, timestamp: Date, editedAt: Date? = nil, reply: ReplyPreview? = nil, reactions: [Reaction] = [], attachments: [Attachment] = [], mentions: [User] = [], mentionsMe: Bool = false, nonce: String? = nil, delivery: DeliveryState = .sent) {
        self.id = id; self.channelID = channelID; self.author = author; self.content = content; self.timestamp = timestamp
        self.editedAt = editedAt; self.reply = reply; self.reactions = reactions; self.attachments = attachments
        self.mentions = mentions; self.mentionsMe = mentionsMe; self.nonce = nonce; self.delivery = delivery
    }
}

public struct MessageDraft: Hashable, Sendable {
    public var content: String
    public var nonce: String
    public var replyTo: Snowflake?
    public init(content: String, nonce: String, replyTo: Snowflake? = nil) { self.content = content; self.nonce = nonce; self.replyTo = replyTo }
}
