import Foundation

/// A server tag (`primary_guild`): up to four characters and an optional badge, issued by one server.
public struct GuildTag: Hashable, Sendable {
    public var guildID: Snowflake
    public var tag: String
    public var badgeURL: URL?
    public init(guildID: Snowflake, tag: String, badgeURL: URL? = nil) {
        self.guildID = guildID; self.tag = tag; self.badgeURL = badgeURL
    }
}

/// One of the four game boards on a profile.
public struct ProfileBoard: Hashable, Sendable, Identifiable {
    public enum Kind: String, Hashable, Sendable, CaseIterable {
        case favorite, rotation, played, wishlist
        public var title: String { LocalizedString.string("profile.board.\(rawValue)") }
    }
    public struct Entry: Hashable, Sendable {
        public var gameID: Snowflake
        public var comment: String?
        public var tags: [String]
        public init(gameID: Snowflake, comment: String? = nil, tags: [String] = []) {
            self.gameID = gameID; self.comment = comment; self.tags = tags
        }
    }
    public var kind: Kind
    public var games: [Entry]
    public var id: Kind { kind }
    public init(kind: Kind, games: [Entry]) { self.kind = kind; self.games = games }
}

/// A game's name and artwork, looked up for a board entry.
public struct GameInfo: Hashable, Sendable {
    public var id: Snowflake
    public var name: String
    public var iconURL: URL?
    public var coverURL: URL?
    public init(id: Snowflake, name: String, iconURL: URL? = nil, coverURL: URL? = nil) {
        self.id = id; self.name = name; self.iconURL = iconURL; self.coverURL = coverURL
    }
}

/// The signed-in account's own profile in one server.
public struct ServerProfile: Hashable, Sendable {
    public var nick: String
    public var bio: String
    public var pronouns: String
    public var avatarURL: URL?
    public var bannerURL: URL?
    public init(nick: String = "", bio: String = "", pronouns: String = "",
                avatarURL: URL? = nil, bannerURL: URL? = nil) {
        self.nick = nick; self.bio = bio; self.pronouns = pronouns
        self.avatarURL = avatarURL; self.bannerURL = bannerURL
    }
}

/// A change to a nickname, avatar or banner. `nil` fields of a patch stay as they are.
public enum ServerProfileChange: Hashable, Sendable {
    case set(String)
    case clear
}

public struct ServerProfilePatch: Hashable, Sendable {
    public var nick: ServerProfileChange?
    /// A `data:image/...;base64,` URI.
    public var avatar: ServerProfileChange?
    public var banner: ServerProfileChange?
    public var bio: String?
    public var pronouns: String?
    public var isEmpty: Bool { nick == nil && avatar == nil && banner == nil && bio == nil && pronouns == nil }
    public init(nick: ServerProfileChange? = nil, avatar: ServerProfileChange? = nil,
                banner: ServerProfileChange? = nil, bio: String? = nil, pronouns: String? = nil) {
        self.nick = nick; self.avatar = avatar; self.banner = banner; self.bio = bio; self.pronouns = pronouns
    }
}

/// The user's own Rich Presence draft. Strings stay as typed; the core validates them.
public struct CustomActivity: Hashable, Codable, Sendable {
    public enum Kind: Int, CaseIterable, Codable, Sendable, Identifiable {
        case playing = 0, streaming = 1, listening = 2, watching = 3, competing = 5
        public var id: Int { rawValue }
        public var title: String { LocalizedString.string("activity.custom.kind.\(String(describing: self))") }
    }
    public enum Timer: String, CaseIterable, Codable, Sendable, Identifiable {
        /// No timer; counting up from when the activity was applied; or the chosen start and end.
        case none, elapsed, range
        public var id: String { rawValue }
        public var title: String { LocalizedString.string("activity.custom.timer.\(rawValue)") }
    }
    public struct Button: Hashable, Codable, Sendable {
        public var label: String
        public var url: String
        public init(label: String = "", url: String = "") { self.label = label; self.url = url }
        public var isEmpty: Bool { label.isEmpty && url.isEmpty }
    }

    public var kind: Kind = .playing
    public var name = ""
    public var applicationID = ""
    public var details = ""
    public var state = ""
    public var streamURL = ""
    public var timer: Timer = .none
    public var start = Date()
    public var end = Date().addingTimeInterval(3600)
    public var largeImage = ""
    public var largeText = ""
    public var smallImage = ""
    public var smallText = ""
    public var buttons = [Button(), Button()]
    public var partyCurrent = 0
    public var partyMax = 0
    /// The moment `.elapsed` counts from, set when the activity is applied.
    public var appliedAt: Date?

    public init() {}

    /// The start and end the presence carries, in the order Discord reads them.
    var timestamps: (start: Date?, end: Date?) {
        switch timer {
        case .none: (nil, nil)
        case .elapsed: (appliedAt, nil)
        case .range: (start, end)
        }
    }

    /// What the preview card shows.
    public var preview: RichActivity {
        let times = timestamps
        let web: (String) -> URL? = { URL(string: $0).flatMap { $0.scheme == "https" ? $0 : nil } }
        let shownButtons = buttons.compactMap { button in
            web(button.url).flatMap { button.label.isEmpty ? nil : RichActivityButton(label: button.label, url: $0) }
        }
        return RichActivity(kind: UInt64(kind.rawValue), name: name, state: state.isEmpty ? nil : state,
                            details: details.isEmpty ? nil : details, url: web(streamURL),
                            largeImage: web(largeImage), largeText: largeText.isEmpty ? nil : largeText,
                            smallImage: web(smallImage), smallText: smallText.isEmpty ? nil : smallText,
                            start: times.start ?? (timer == .elapsed ? Date() : nil), end: times.end,
                            partyCurrent: partyCurrent > 0 ? partyCurrent : nil,
                            partyMax: partyMax > 0 ? partyMax : nil, buttons: shownButtons)
    }
}
