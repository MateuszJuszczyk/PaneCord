import Foundation

/// One emoji in a guild preview. A unicode emoji carries no id, so both fields stay
/// optional rather than the row being dropped.
public struct GuildPreviewEmoji: Hashable, Sendable {
    public var id: Snowflake?
    public var name: String?
    public var isAnimated: Bool
    public var isAvailable: Bool

    public init(id: Snowflake? = nil, name: String? = nil, isAnimated: Bool = false,
                isAvailable: Bool = false) {
        self.id = id
        self.name = name
        self.isAnimated = isAnimated
        self.isAvailable = isAvailable
    }

    /// The text a message would use for this emoji, or the name alone when it has no id.
    public var display: String {
        guard let name, !name.isEmpty else { return "?" }
        guard id != nil else { return name }
        return ":\(name):"
    }
}

/// One sticker in a guild preview. `formatType` is Discord's small enum: 1 PNG, 2 APNG,
/// 3 Lottie, 4 GIF.
public struct GuildPreviewSticker: Hashable, Sendable {
    public var id: Snowflake
    public var name: String
    public var description: String?
    public var tags: String?
    public var formatType: Int?
    public var isAvailable: Bool

    public init(id: Snowflake, name: String, description: String? = nil, tags: String? = nil,
                formatType: Int? = nil, isAvailable: Bool = false) {
        self.id = id
        self.name = name
        self.description = description
        self.tags = tags
        self.formatType = formatType
        self.isAvailable = isAvailable
    }

    /// The format as a word, or nil for a value this build does not know.
    public var formatName: String? {
        switch formatType {
        case 1: return "PNG"
        case 2: return "APNG"
        case 3: return "Lottie"
        case 4: return "GIF"
        default: return nil
        }
    }
}

/// A guild's public preview. Discord answers this for a guild the account is not in, as
/// long as the guild is discoverable, so it is the only way to look before joining.
public struct GuildPreview: Identifiable, Hashable, Sendable {
    public var id: Snowflake
    public var name: String
    /// The icon hash, not a URL. The core reports the raw field.
    public var iconHash: String?
    public var splashHash: String?
    public var discoverySplashHash: String?
    public var description: String?
    public var features: [String]
    public var emojis: [GuildPreviewEmoji]
    public var stickers: [GuildPreviewSticker]
    public var memberCount: Int?
    public var presenceCount: Int?

    public init(id: Snowflake, name: String, iconHash: String? = nil, splashHash: String? = nil,
                discoverySplashHash: String? = nil, description: String? = nil,
                features: [String] = [], emojis: [GuildPreviewEmoji] = [],
                stickers: [GuildPreviewSticker] = [], memberCount: Int? = nil,
                presenceCount: Int? = nil) {
        self.id = id
        self.name = name
        self.iconHash = iconHash
        self.splashHash = splashHash
        self.discoverySplashHash = discoverySplashHash
        self.description = description
        self.features = features
        self.emojis = emojis
        self.stickers = stickers
        self.memberCount = memberCount
        self.presenceCount = presenceCount
    }

    /// "1,234 members · 56 online", skipping a count the core did not report.
    public var counts: String {
        var parts: [String] = []
        if let memberCount {
            parts.append(memberCount == 1 ? LocalizedString.string("guild.count.member") : LocalizedString.string("guild.count.members", memberCount.localized))
        }
        if let presenceCount { parts.append(LocalizedString.string("guild.count.online", presenceCount.localized)) }
        return parts.joined(separator: " · ")
    }

    /// The first letters of up to three words, for the placeholder tile.
    public var initials: String {
        let words = name.split(separator: " ").filter { $0.first?.isLetter ?? false }
        return String(words.prefix(3).compactMap(\.first))
    }

    /// The features worth naming in the sheet. Discord's list is long and mostly internal,
    /// so only the ones a member would recognise are surfaced.
    public var notableFeatures: [String] {
        let known: [String: String] = [
            "COMMUNITY": "sidebar.title.community",
            "DISCOVERABLE": "guild.feature.discoverable",
            "PARTNERED": "members.discovery.badgePartnered",
            "VERIFIED": "members.discovery.badgeVerified",
            "NEWS": "guild.feature.announcementChannels",
            "ANIMATED_ICON": "guild.feature.animatedIcon",
            "BANNER": "members.settings.banner",
            "VANITY_URL": "guild.feature.vanityUrl",
            "INVITE_SPLASH": "members.settings.splash",
            "MEMBER_VERIFICATION_GATE_ENABLED": "members.screening.title",
            "WELCOME_SCREEN_ENABLED": "members.welcome.title",
            "PRIVATE_THREADS": "guild.feature.privateThreads",
            "THREADS_ENABLED": "chat.threads.title",
            "ROLE_ICONS": "guild.feature.roleIcons",
            "SOUNDBOARD": "voice.soundboard.title",
            "GUILD_WEB_PAGE_VANITY_URL": "guild.feature.webPage",
        ]
        return features.compactMap { known[$0].map { LocalizedString.string($0) } }
    }
}
