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

public extension User {
    /// What the person is doing, in the interface language.
    var activityLine: String? {
        guard let line = activities.first else { return nil }
        return richActivities.first { $0.summary == line }?.line ?? line
    }
}

/// A presence the account can choose. `PresenceStatus` also carries the states the core
/// reports but the user cannot set.
public enum AccountStatus: String, Sendable, CaseIterable, Identifiable {
    case online, idle, dnd, invisible

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .online: LocalizedString.string("sidebar.panel.online")
        case .idle: LocalizedString.string("sidebar.panel.idle")
        case .dnd: LocalizedString.string("sidebar.panel.dnd")
        case .invisible: LocalizedString.string("sidebar.panel.invisible")
        }
    }

    /// The presence the mock reports for this choice.
    var presence: PresenceStatus {
        switch self {
        case .online: .online
        case .idle: .idle
        case .dnd: .dnd
        case .invisible: .offline
        }
    }
}

/// Who may send the account a direct message. Discord stores this as one object, so
/// the three toggles travel together.
public struct FriendSourceFlags: Equatable, Sendable {
    public var all: Bool
    public var mutualGuilds: Bool
    public var mutualFriends: Bool

    public init(all: Bool = false, mutualGuilds: Bool = false, mutualFriends: Bool = false) {
        self.all = all
        self.mutualGuilds = mutualGuilds
        self.mutualFriends = mutualFriends
    }
}

/// One account settings update. Only the supplied fields change, which keeps the FFI
/// patch type out of the protocol.
public struct AccountSettingsPatch: Equatable, Sendable {
    public var status: AccountStatus?
    public var customStatusText: String?
    public var customStatusEmoji: String?
    public var clearCustomStatus: Bool
    public var theme: String?
    public var locale: String?
    public var messageDisplayCompact: Bool?
    public var inlineAttachmentMedia: Bool?
    public var renderEmbeds: Bool?
    public var gifAutoPlay: Bool?
    public var animateEmoji: Bool?
    /// 0 disabled, 1 members without roles, 2 all members.
    public var explicitContentFilter: UInt8?
    public var friendSourceFlags: FriendSourceFlags?
    public var defaultGuildsRestricted: Bool?
    /// The guilds whose members cannot DM the account.
    public var restrictedGuilds: [Snowflake]?
    public var allowAccessibilityDetection: Bool?
    public var detectPlatformAccounts: Bool?
    public var passwordless: Bool?
    public var contactSyncEnabled: Bool?
    public var activityJoiningRestricted: Bool?
    public var viewNsfwGuilds: Bool?
    public var viewNsfwCommands: Bool?
    public var developerMode: Bool?
    public var disableGamesTab: Bool?
    public var enableTtsCommand: Bool?
    public var streamNotificationsEnabled: Bool?
    public var showCurrentGame: Bool?

    public init(status: AccountStatus? = nil, customStatusText: String? = nil, customStatusEmoji: String? = nil,
                clearCustomStatus: Bool = false, theme: String? = nil, locale: String? = nil,
                messageDisplayCompact: Bool? = nil, inlineAttachmentMedia: Bool? = nil,
                renderEmbeds: Bool? = nil, gifAutoPlay: Bool? = nil, animateEmoji: Bool? = nil,
                explicitContentFilter: UInt8? = nil, friendSourceFlags: FriendSourceFlags? = nil,
                defaultGuildsRestricted: Bool? = nil, restrictedGuilds: [Snowflake]? = nil,
                allowAccessibilityDetection: Bool? = nil, detectPlatformAccounts: Bool? = nil,
                passwordless: Bool? = nil, contactSyncEnabled: Bool? = nil,
                activityJoiningRestricted: Bool? = nil, viewNsfwGuilds: Bool? = nil,
                viewNsfwCommands: Bool? = nil, developerMode: Bool? = nil,
                disableGamesTab: Bool? = nil, enableTtsCommand: Bool? = nil,
                streamNotificationsEnabled: Bool? = nil, showCurrentGame: Bool? = nil) {
        self.status = status
        self.customStatusText = customStatusText
        self.customStatusEmoji = customStatusEmoji
        self.clearCustomStatus = clearCustomStatus
        self.theme = theme
        self.locale = locale
        self.messageDisplayCompact = messageDisplayCompact
        self.inlineAttachmentMedia = inlineAttachmentMedia
        self.renderEmbeds = renderEmbeds
        self.gifAutoPlay = gifAutoPlay
        self.animateEmoji = animateEmoji
        self.explicitContentFilter = explicitContentFilter
        self.friendSourceFlags = friendSourceFlags
        self.defaultGuildsRestricted = defaultGuildsRestricted
        self.restrictedGuilds = restrictedGuilds
        self.allowAccessibilityDetection = allowAccessibilityDetection
        self.detectPlatformAccounts = detectPlatformAccounts
        self.passwordless = passwordless
        self.contactSyncEnabled = contactSyncEnabled
        self.activityJoiningRestricted = activityJoiningRestricted
        self.viewNsfwGuilds = viewNsfwGuilds
        self.viewNsfwCommands = viewNsfwCommands
        self.developerMode = developerMode
        self.disableGamesTab = disableGamesTab
        self.enableTtsCommand = enableTtsCommand
        self.streamNotificationsEnabled = streamNotificationsEnabled
        self.showCurrentGame = showCurrentGame
    }

    /// True when the patch would change nothing, which the core rejects.
    public var isEmpty: Bool {
        status == nil && customStatusText == nil && customStatusEmoji == nil && !clearCustomStatus
            && theme == nil && locale == nil && messageDisplayCompact == nil
            && inlineAttachmentMedia == nil && renderEmbeds == nil && gifAutoPlay == nil && animateEmoji == nil
            && explicitContentFilter == nil && friendSourceFlags == nil && defaultGuildsRestricted == nil
            && restrictedGuilds == nil && allowAccessibilityDetection == nil && detectPlatformAccounts == nil
            && passwordless == nil && contactSyncEnabled == nil && activityJoiningRestricted == nil
            && viewNsfwGuilds == nil && viewNsfwCommands == nil && developerMode == nil
            && disableGamesTab == nil && enableTtsCommand == nil && streamNotificationsEnabled == nil
            && showCurrentGame == nil
    }
}

/// The account preferences the core projects. A nil field means the core has not
/// reported that preference, so its control keeps its default.
public struct UserSettings: Equatable, Sendable {
    public var theme: String?
    public var locale: String?
    public var messageDisplayCompact: Bool?
    public var inlineAttachmentMedia: Bool?
    public var renderEmbeds: Bool?
    public var gifAutoPlay: Bool?
    public var animateEmoji: Bool?
    public var explicitContentFilter: UInt8?
    public var friendSourceFlags: FriendSourceFlags?
    public var defaultGuildsRestricted: Bool?
    /// Empty when the core has not reported the list, which reads the same as no
    /// restricted guilds.
    public var restrictedGuilds: [Snowflake]
    /// True when message requests from strangers are filtered.
    public var filterRequests: Bool?
    /// The guilds whose message requests are not filtered.
    public var unfilteredGuilds: [Snowflake]
    public var allowAccessibilityDetection: Bool?
    public var detectPlatformAccounts: Bool?
    public var passwordless: Bool?
    public var contactSyncEnabled: Bool?
    public var activityJoiningRestricted: Bool?
    public var viewNsfwGuilds: Bool?
    public var viewNsfwCommands: Bool?
    public var developerMode: Bool?
    public var disableGamesTab: Bool?
    public var enableTtsCommand: Bool?
    public var streamNotificationsEnabled: Bool?
    public var showCurrentGame: Bool?

    public init(theme: String? = nil, locale: String? = nil, messageDisplayCompact: Bool? = nil,
                inlineAttachmentMedia: Bool? = nil, renderEmbeds: Bool? = nil,
                gifAutoPlay: Bool? = nil, animateEmoji: Bool? = nil,
                explicitContentFilter: UInt8? = nil, friendSourceFlags: FriendSourceFlags? = nil,
                defaultGuildsRestricted: Bool? = nil, restrictedGuilds: [Snowflake] = [],
                allowAccessibilityDetection: Bool? = nil, detectPlatformAccounts: Bool? = nil,
                passwordless: Bool? = nil, contactSyncEnabled: Bool? = nil,
                activityJoiningRestricted: Bool? = nil, viewNsfwGuilds: Bool? = nil,
                viewNsfwCommands: Bool? = nil, developerMode: Bool? = nil,
                disableGamesTab: Bool? = nil, enableTtsCommand: Bool? = nil,
                streamNotificationsEnabled: Bool? = nil, showCurrentGame: Bool? = nil,
                filterRequests: Bool? = nil, unfilteredGuilds: [Snowflake] = []) {
        self.theme = theme; self.locale = locale
        self.messageDisplayCompact = messageDisplayCompact
        self.inlineAttachmentMedia = inlineAttachmentMedia
        self.renderEmbeds = renderEmbeds
        self.gifAutoPlay = gifAutoPlay
        self.animateEmoji = animateEmoji
        self.explicitContentFilter = explicitContentFilter
        self.friendSourceFlags = friendSourceFlags
        self.defaultGuildsRestricted = defaultGuildsRestricted
        self.restrictedGuilds = restrictedGuilds
        self.filterRequests = filterRequests
        self.unfilteredGuilds = unfilteredGuilds
        self.allowAccessibilityDetection = allowAccessibilityDetection
        self.detectPlatformAccounts = detectPlatformAccounts
        self.passwordless = passwordless
        self.contactSyncEnabled = contactSyncEnabled
        self.activityJoiningRestricted = activityJoiningRestricted
        self.viewNsfwGuilds = viewNsfwGuilds
        self.viewNsfwCommands = viewNsfwCommands
        self.developerMode = developerMode
        self.disableGamesTab = disableGamesTab
        self.enableTtsCommand = enableTtsCommand
        self.streamNotificationsEnabled = streamNotificationsEnabled
        self.showCurrentGame = showCurrentGame
    }

    /// These preferences with the supplied patch folded in, so a service without a
    /// projection still shows the write.
    public func merging(_ patch: AccountSettingsPatch) -> UserSettings {
        var result = self
        if let theme = patch.theme { result.theme = theme }
        if let locale = patch.locale { result.locale = locale }
        if let value = patch.messageDisplayCompact { result.messageDisplayCompact = value }
        if let value = patch.inlineAttachmentMedia { result.inlineAttachmentMedia = value }
        if let value = patch.renderEmbeds { result.renderEmbeds = value }
        if let value = patch.gifAutoPlay { result.gifAutoPlay = value }
        if let value = patch.animateEmoji { result.animateEmoji = value }
        if let value = patch.explicitContentFilter { result.explicitContentFilter = value }
        if let value = patch.friendSourceFlags { result.friendSourceFlags = value }
        if let value = patch.defaultGuildsRestricted { result.defaultGuildsRestricted = value }
        if let value = patch.restrictedGuilds { result.restrictedGuilds = value }
        if let value = patch.allowAccessibilityDetection { result.allowAccessibilityDetection = value }
        if let value = patch.detectPlatformAccounts { result.detectPlatformAccounts = value }
        if let value = patch.passwordless { result.passwordless = value }
        if let value = patch.contactSyncEnabled { result.contactSyncEnabled = value }
        if let value = patch.activityJoiningRestricted { result.activityJoiningRestricted = value }
        if let value = patch.viewNsfwGuilds { result.viewNsfwGuilds = value }
        if let value = patch.viewNsfwCommands { result.viewNsfwCommands = value }
        if let value = patch.developerMode { result.developerMode = value }
        if let value = patch.disableGamesTab { result.disableGamesTab = value }
        if let value = patch.enableTtsCommand { result.enableTtsCommand = value }
        if let value = patch.streamNotificationsEnabled { result.streamNotificationsEnabled = value }
        if let value = patch.showCurrentGame { result.showCurrentGame = value }
        return result
    }
}

/// One equipped avatar decoration. The artwork is a preset image Discord paints 1.2x the
/// avatar it surrounds; `asset` is the preset hash and doubles as the cache key.
public struct AvatarDecoration: Hashable, Sendable {
    public var asset: String
    /// The shop SKU, or 0 when the payload carried none.
    public var sku: UInt64
    public var url: URL
    /// `a_` presets are animated.
    public var isAnimated: Bool
    /// Set while the decoration is rented; nil for a permanent one.
    public var expiresAt: Date?

    public init(asset: String, sku: UInt64, url: URL, isAnimated: Bool, expiresAt: Date? = nil) {
        self.asset = asset; self.sku = sku; self.url = url
        self.isAnimated = isAnimated; self.expiresAt = expiresAt
    }

    /// Whether the decoration is still equipped at `now`. A rented decoration that ran out is
    /// not drawn, so a stale projection cannot show artwork the account no longer owns.
    public func isActive(at now: Date = Date()) -> Bool {
        expiresAt.map { $0 > now } ?? true
    }
}

/// The named background tint of a nameplate. `none` draws no gradient.
public enum NameplatePalette: String, CaseIterable, Hashable, Sendable {
    case none, crimson, berry, sky, teal, forest, bubbleGum = "bubble_gum"
    case violet, cobalt, clover, lemon, white, black

    /// The dark and light 0xRRGGBB tints, or nil when the palette draws no gradient.
    public var colors: (dark: UInt32, light: UInt32)? {
        switch self {
        case .none: return nil
        case .crimson: return (0x900007, 0xE7040F)
        case .berry: return (0x893A99, 0xB11FCF)
        case .sky: return (0x0080B7, 0x56CCFF)
        case .teal: return (0x086460, 0x7DEED7)
        case .forest: return (0x2D5401, 0x6AA624)
        case .bubbleGum: return (0xDC3E97, 0xF957B3)
        case .violet: return (0x730BC8, 0x972FED)
        case .cobalt: return (0x0131C2, 0x4278FF)
        case .clover: return (0x047B20, 0x63CD5A)
        case .lemon: return (0xF6CD12, 0xFED400)
        case .white: return (0xFFFFFF, 0xFFFFFF)
        case .black: return (0x000000, 0x000000)
        }
    }
}

/// The official client's display name effects. An unknown effect draws as a solid colour.
public enum NameEffect: String, CaseIterable, Hashable, Sendable {
    case solid, gradient, neon, toon, pop, glow, prism, gummy

    /// Whether the effect paints more than one colour, so a single-colour style stays solid.
    public var isGradient: Bool { self != .solid }
}

/// A Nitro display name style: a font, an effect and one to four 0xRRGGBB colours.
public struct NameStyle: Hashable, Sendable {
    /// The client's font ID, or 0 for the default font.
    public var font: UInt32
    public var effect: NameEffect
    /// 0xRRGGBB colours, one to four.
    public var colors: [UInt32]

    public init(font: UInt32, effect: NameEffect, colors: [UInt32]) {
        self.font = font; self.effect = effect; self.colors = colors
    }

    /// Whether the name should be painted as a gradient. A single colour or a solid effect is
    /// not a gradient, so the caller keeps its solid style.
    public var paintsGradient: Bool { effect.isGradient && colors.count > 1 }
}

/// One equipped nameplate: artwork behind a display name, plus an optional tint.
public struct Nameplate: Hashable, Sendable {
    /// The asset folder path, which is also the cache key.
    public var asset: String
    /// The shop SKU, or 0 when the payload carried none.
    public var sku: UInt64
    /// The accessibility description, or an empty string when the payload carried none.
    public var label: String
    public var palette: NameplatePalette
    /// The still artwork.
    public var url: URL
    /// The animated artwork, or nil when the SKU is unknown.
    public var animatedURL: URL?
    /// Set while the nameplate is rented; nil for a permanent one.
    public var expiresAt: Date?

    public init(asset: String, sku: UInt64, label: String, palette: NameplatePalette,
                url: URL, animatedURL: URL? = nil, expiresAt: Date? = nil) {
        self.asset = asset; self.sku = sku; self.label = label; self.palette = palette
        self.url = url; self.animatedURL = animatedURL; self.expiresAt = expiresAt
    }

    /// Whether the nameplate is still equipped at `now`. A rented nameplate that ran out is not
    /// drawn, so a stale projection cannot show artwork the account no longer owns.
    public func isActive(at now: Date = Date()) -> Bool {
        expiresAt.map { $0 > now } ?? true
    }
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
    public var customStatusText: String?
    /// The same activities as `activities`, with images, timers, party and buttons.
    /// Custom statuses are excluded: they stay in `activities`.
    public var richActivities: [RichActivity]
    /// The avatar decoration this user has equipped, if any.
    public var avatarDecoration: AvatarDecoration?
    /// The nameplate this user has equipped, if any.
    public var nameplate: Nameplate?
    /// The Nitro display name style this user has equipped, if any.
    public var nameStyle: NameStyle?
    /// The server tag this user wears, if any.
    public var guildTag: GuildTag?

    public init(id: Snowflake, username: String, displayName: String, avatarHue: Double, status: PresenceStatus = .online, isBot: Bool = false, avatarURL: URL? = nil, activities: [String] = [], customStatusText: String? = nil, richActivities: [RichActivity] = [], avatarDecoration: AvatarDecoration? = nil, nameplate: Nameplate? = nil, nameStyle: NameStyle? = nil, guildTag: GuildTag? = nil) {
        self.id = id; self.username = username; self.displayName = displayName
        self.avatarHue = avatarHue; self.status = status; self.isBot = isBot; self.avatarURL = avatarURL; self.activities = activities
        self.customStatusText = customStatusText
        self.richActivities = richActivities; self.avatarDecoration = avatarDecoration
        self.nameplate = nameplate; self.nameStyle = nameStyle; self.guildTag = guildTag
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
    public var isMentionable: Bool
    /// Owned by an integration, so the guild cannot rename, recolour, delete or reorder it.
    public var isManaged: Bool
    /// Raw permission bitfield. 0 means the role grants nothing.
    public var permissions: UInt64
    public init(id: Snowflake, name: String, color: UInt32?, position: Int, isHoisted: Bool,
                isMentionable: Bool = false, isManaged: Bool = false, permissions: UInt64 = 0) {
        self.id = id; self.name = name; self.color = color; self.position = position; self.isHoisted = isHoisted
        self.isMentionable = isMentionable; self.isManaged = isManaged; self.permissions = permissions
    }
}

public struct Member: Identifiable, Hashable, Sendable {
    public var id: Snowflake { user.id }
    public var user: User
    public var nickname: String?
    /// Sorted by position, highest first.
    public var roles: [Role]
    /// Set while the member is timed out. Only a member response carries it, so a
    /// directory projection reports nil even for a timed-out member.
    public var timeoutUntil: Date?
    /// Server mute and deafen as the member response reports them. A directory
    /// projection does not carry either, so it reports false.
    public var isServerMuted: Bool
    public var isServerDeafened: Bool
    /// Discord's member flags. Bit 1 is COMPLETED_ONBOARDING and bit 2 is
    /// BYPASSES_VERIFICATION; either means the member owes no screening form.
    public var flags: UInt64
    public init(user: User, nickname: String? = nil, roles: [Role], timeoutUntil: Date? = nil,
                isServerMuted: Bool = false, isServerDeafened: Bool = false, flags: UInt64 = 0) {
        self.user = user; self.nickname = nickname; self.roles = roles.sorted { $0.position > $1.position }
        self.timeoutUntil = timeoutUntil
        self.isServerMuted = isServerMuted; self.isServerDeafened = isServerDeafened
        self.flags = flags
    }
    public var displayName: String { nickname ?? user.displayName }
    public var colorRole: Role? { roles.first { $0.color != nil } }
    public var hoistRole: Role? { roles.first { $0.isHoisted } }

    /// Whether this member still owes the guild's screening form. Discord sets
    /// COMPLETED_ONBOARDING (bit 1) once the form is accepted and BYPASSES_VERIFICATION
    /// (bit 2) for a member the guild exempts, so either clears the prompt.
    public var hasCompletedScreening: Bool {
        flags & MemberFlags.completedOnboarding != 0 || flags & MemberFlags.bypassesVerification != 0
    }
}

/// The member flags this client reads. Discord documents the rest, but nothing here uses them.
public enum MemberFlags {
    public static let didRejoin: UInt64 = 1 << 0
    public static let completedOnboarding: UInt64 = 1 << 1
    public static let bypassesVerification: UInt64 = 1 << 2
    public static let startedOnboarding: UInt64 = 1 << 3
}

/// The outcome of applying one role to several members. Discord has no bulk role route, so
/// the client issues one call per member and reports which ones failed rather than stopping
/// at the first error.
public struct BulkRoleResult: Equatable, Sendable {
    /// The members the role was applied to.
    public var succeeded: [Snowflake]
    /// The members the service refused, in the order they were attempted.
    public var failed: [Snowflake]
    /// Members never attempted because the run was cancelled or its context changed.
    public var notAttempted: [Snowflake]
    public init(succeeded: [Snowflake] = [], failed: [Snowflake] = [], notAttempted: [Snowflake] = []) {
        self.succeeded = succeeded; self.failed = failed; self.notAttempted = notAttempted
    }

    /// Whether every member was updated.
    public var isComplete: Bool { failed.isEmpty && notAttempted.isEmpty }
    /// How many members were attempted.
    public var attempted: Int { succeeded.count + failed.count }
}

/// The moderation permissions the signed-in member holds in one guild. Each one gates a
/// different bulk action, so the member list offers only what the account can actually do.
public struct ModerationPermissions: Equatable, Sendable {
    public var canKick: Bool
    public var canBan: Bool
    public var canTimeout: Bool
    public var canRename: Bool
    public init(canKick: Bool = false, canBan: Bool = false, canTimeout: Bool = false,
                canRename: Bool = false) {
        self.canKick = canKick; self.canBan = canBan
        self.canTimeout = canTimeout; self.canRename = canRename
    }

    /// Whether any bulk moderation action is available.
    public var canModerate: Bool { canKick || canBan || canTimeout || canRename }
}

/// The outcome of one bulk moderation action — a nickname, a timeout, a kick or a ban.
/// Discord has no bulk route for any of them, so the client issues one call per member and
/// reports which ones failed rather than stopping at the first error.
public struct BulkModerationResult: Equatable, Sendable {
    /// The members the service accepted.
    public var succeeded: [Snowflake]
    /// The members the service refused, in the order they were attempted.
    public var failed: [Snowflake]
    /// Members never attempted because the run was stopped, cancelled, or its
    /// guild/account context changed underneath it. Kept apart from `failed` so a
    /// stopped run never reads as a refusal.
    public var notAttempted: [Snowflake]
    public init(succeeded: [Snowflake] = [], failed: [Snowflake] = [], notAttempted: [Snowflake] = []) {
        self.succeeded = succeeded; self.failed = failed; self.notAttempted = notAttempted
    }

    /// Whether every member was updated.
    public var isComplete: Bool { failed.isEmpty && notAttempted.isEmpty }
    /// How many members were attempted.
    public var attempted: Int { succeeded.count + failed.count }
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
    /// The matching `GuildFolderEntry.key`, so a rail row can name the layout entry it
    /// stands for without a second lookup.
    public var folderKey: String {
        switch self {
        case .guild(let g): "server-\(g.id)"
        case .folder(let f): "folder-\(f.id)"
        }
    }
}

/// One editable entry of the rail layout: a folder when `id` is set, otherwise a single
/// server shown outside any folder. This is the shape Discord stores, not the shape the
/// rail draws, so it survives a save and a reload unchanged.
public struct GuildFolderEntry: Equatable, Sendable {
    public var id: Snowflake?
    public var guildIDs: [Snowflake]
    public var name: String?
    public var color: UInt32?
    public init(id: Snowflake? = nil, guildIDs: [Snowflake], name: String? = nil, color: UInt32? = nil) {
        self.id = id; self.guildIDs = guildIDs; self.name = name; self.color = color
    }
    public var isFolder: Bool { id != nil }
    /// Stable row identity: the folder id, or the lone server's id.
    public var key: String { id.map { "folder-\($0)" } ?? "server-\(guildIDs.first ?? 0)" }
}

/// The account's whole rail layout, in the order it is drawn.
public struct GuildFolderLayout: Equatable, Sendable {
    public var folders: [GuildFolderEntry]
    /// Discord's data version for the entire settings blob, not a folder version. A save
    /// sends it back so Discord can refuse a write built on a stale read.
    public var version: UInt64
    public init(folders: [GuildFolderEntry] = [], version: UInt64 = 0) {
        self.folders = folders; self.version = version
    }
    public var isEmpty: Bool { folders.isEmpty }
    /// Every guild the layout places, in rail order.
    public var guildIDs: [Snowflake] { folders.flatMap(\.guildIDs) }
    public func folder(holding guild: Snowflake) -> GuildFolderEntry? {
        folders.first { $0.guildIDs.contains(guild) }
    }
}

/// One member of a thread, as the gateway's roster event names them.
public struct ThreadMember: Identifiable, Equatable, Sendable {
    public var userID: Snowflake
    public var joinTimestamp: String?
    public var flags: UInt64?
    /// The name the roster itself carried, for people the member list has not loaded.
    public var name: String?
    public var id: Snowflake { userID }
    public init(userID: Snowflake, joinTimestamp: String? = nil, flags: UInt64? = nil, name: String? = nil) {
        self.userID = userID; self.joinTimestamp = joinTimestamp; self.flags = flags; self.name = name
    }
}

/// Who is in one thread. `memberCount` is Discord's own total, which can exceed the members
/// it listed, so the two are kept apart rather than derived from each other.
public struct ThreadRoster: Equatable, Sendable {
    public var threadID: Snowflake
    public var memberCount: UInt64?
    public var members: [ThreadMember]
    public init(threadID: Snowflake, memberCount: UInt64? = nil, members: [ThreadMember] = []) {
        self.threadID = threadID; self.memberCount = memberCount; self.members = members
    }
    /// The count to show: Discord's own total when it named one, otherwise the listed rows.
    public var displayCount: Int { Int(memberCount ?? UInt64(members.count)) }
    public var isEmpty: Bool { members.isEmpty }
}

/// The account's frequently used emoji, as the settings blob stores it.
///
/// Discord keeps the message and reaction rankings apart, so an emoji used as a reaction
/// does not climb the message ranking. A key is a custom emoji id or a unicode emoji's
/// Discord name.
public struct EmojiFrecency: Equatable, Sendable {
    /// Keys used in messages, most used first.
    public var messages: [String]
    /// Keys used as reactions, most used first.
    public var reactions: [String]
    /// Discord's data version for the entire settings blob, not a ranking version.
    public var version: UInt64
    /// How many keys the picker shows. Discord ranks more than it displays.
    public static let displayLimit = 24
    public init(messages: [String] = [], reactions: [String] = [], version: UInt64 = 0) {
        self.messages = messages
        self.reactions = reactions
        self.version = version
    }
    /// The keys the picker shows, messages first and reactions after, without repeats.
    public var displayKeys: [String] {
        var seen = Set<String>()
        return (messages + reactions).filter { seen.insert($0).inserted }
            .prefix(Self.displayLimit).map { $0 }
    }
}

/// The account's voice idle timeout, as the settings blob stores it.
///
/// The legacy settings event Discord no longer sends does not carry it, so it is read and
/// written through `settings-proto/1` instead of the profile patch.
public struct VoiceSettings: Equatable, Sendable {
    /// Seconds of inactivity after which Discord disconnects the account from voice. Nil
    /// when the blob does not name one, which is not the same as zero.
    public var idleTimeout: UInt32?
    /// Discord's data version for the entire settings blob, not a voice version. A save
    /// sends it back so Discord can refuse a write built on a stale read.
    public var version: UInt64
    /// The range Discord accepts, in seconds. The pane offers whole minutes inside it.
    public static let idleTimeoutRange: ClosedRange<UInt32> = 60...3600
    public init(idleTimeout: UInt32? = nil, version: UInt64 = 0) {
        self.idleTimeout = idleTimeout
        self.version = version
    }
}

/// The account's messaging privacy, as the settings blob stores it.
///
/// These two facts are not in the legacy settings event Discord no longer sends, so they
/// are read and written through `settings-proto/1` instead of the profile patch.
public struct PrivacySettings: Equatable, Sendable {
    /// True when message requests from strangers are filtered. Nil when the blob does not
    /// name it, which is not the same as false.
    public var filterRequests: Bool?
    /// The servers whose message requests skip the filter.
    public var unfilteredGuilds: [Snowflake]
    /// Discord's data version for the entire settings blob, not a privacy version. A save
    /// sends it back so Discord can refuse a write built on a stale read.
    public var version: UInt64
    public init(filterRequests: Bool? = nil, unfilteredGuilds: [Snowflake] = [], version: UInt64 = 0) {
        self.filterRequests = filterRequests
        self.unfilteredGuilds = unfilteredGuilds
        self.version = version
    }
}

/// What the folder editor sheet is editing: a new folder holding some servers, or an
/// existing one.
public struct GuildFolderEditorRequest: Identifiable, Equatable, Sendable {
    public enum Mode: Equatable, Sendable {
        case create(guilds: [Snowflake])
        case edit(folder: Snowflake)
    }
    public let id = UUID()
    public var mode: Mode
    public var name: String
    public var color: UInt32?
    public init(mode: Mode, name: String = "", color: UInt32? = nil) {
        self.mode = mode; self.name = name; self.color = color
    }
    /// The colours the editor offers. Discord's own client uses the same eight.
    public static let palette: [UInt32] = [
        0x5865f2, 0x3ba55d, 0xfaa61a, 0xed4245,
        0xeb459e, 0x9b59b6, 0x1abc9c, 0x747f8d,
    ]

    /// The catalog key naming one palette colour, so a swatch is never colour-only.
    public static func colorKey(_ rgb: UInt32) -> String {
        switch rgb {
        case 0x5865f2: "rail.folder.color.blue"
        case 0x3ba55d: "rail.folder.color.green"
        case 0xfaa61a: "rail.folder.color.orange"
        case 0xed4245: "rail.folder.color.red"
        case 0xeb459e: "rail.folder.color.pink"
        case 0x9b59b6: "rail.folder.color.purple"
        case 0x1abc9c: "rail.folder.color.teal"
        default: "rail.folder.color.grey"
        }
    }
}

extension GuildFolderLayout {
    /// The next free folder id. Discord's own client hands out small integers here, and
    /// the server accepts any non-zero id that is not already taken.
    var nextFolderID: Snowflake {
        (folders.compactMap(\.id).max() ?? 0) + 1
    }

    /// Put `guild` into `folder`, creating the folder where the guild currently sits when
    /// it does not exist yet. Returns the folder id, or nil when the guild is unknown.
    @discardableResult
    public mutating func move(guild: Snowflake, into folder: Snowflake?) -> Snowflake? {
        guard let index = folders.firstIndex(where: { $0.guildIDs.contains(guild) }) else { return nil }
        let target = folder ?? nextFolderID
        if folders[index].id == target { return target }
        if let existing = folders.firstIndex(where: { $0.id == target }) {
            folders[existing].guildIDs.append(guild)
        } else {
            folders.insert(GuildFolderEntry(id: target, guildIDs: [guild]), at: index)
        }
        detach(guild, keeping: target)
        return target
    }

    /// Take `guild` out of its folder, leaving it as a standalone server in the same place.
    @discardableResult
    public mutating func remove(guild: Snowflake) -> Bool {
        guard let index = folders.firstIndex(where: { $0.guildIDs.contains(guild) }),
              folders[index].isFolder else { return false }
        detach(guild, keeping: nil)
        folders.insert(GuildFolderEntry(guildIDs: [guild]), at: index)
        return true
    }

    /// Remove `guild` from every entry except the one being kept, then drop an entry that
    /// lost its last guild. `keeping` is the folder the guild is moving into, which must
    /// survive even while it is still empty.
    private mutating func detach(_ guild: Snowflake, keeping: Snowflake?) {
        for index in folders.indices {
            if let keeping, folders[index].id == keeping { continue }
            folders[index].guildIDs.removeAll { $0 == guild }
        }
        folders.removeAll { $0.guildIDs.isEmpty && $0.id != keeping }
    }

    /// Create a folder holding `guilds`, placed where the first of them was. Returns the
    /// new folder id, or nil when none of the guilds is in the layout.
    @discardableResult
    public mutating func createFolder(name: String, guilds: [Snowflake], color: UInt32? = nil) -> Snowflake? {
        let present = guilds.filter { id in folders.contains { $0.guildIDs.contains(id) } }
        guard let first = present.first,
              let index = folders.firstIndex(where: { $0.guildIDs.contains(first) }) else { return nil }
        let id = nextFolderID
        folders.insert(GuildFolderEntry(id: id, guildIDs: present, name: name, color: color), at: index)
        for guild in present { detach(guild, keeping: id) }
        return id
    }

    @discardableResult
    public mutating func rename(folder: Snowflake, to name: String) -> Bool {
        guard let index = folders.firstIndex(where: { $0.id == folder }) else { return false }
        folders[index].name = name
        return true
    }

    @discardableResult
    public mutating func recolor(folder: Snowflake, to color: UInt32?) -> Bool {
        guard let index = folders.firstIndex(where: { $0.id == folder }) else { return false }
        folders[index].color = color
        return true
    }

    /// Dissolve a folder, leaving its servers standalone in the same place.
    @discardableResult
    public mutating func dissolve(folder: Snowflake) -> Bool {
        guard let index = folders.firstIndex(where: { $0.id == folder }) else { return false }
        let guilds = folders.remove(at: index).guildIDs
        folders.insert(contentsOf: guilds.map { GuildFolderEntry(guildIDs: [$0]) }, at: index)
        return true
    }

    /// Move one entry to a new index. An unknown key or an out-of-range index leaves the
    /// layout untouched.
    @discardableResult
    public mutating func moveEntry(key: String, to index: Int) -> Bool {
        guard let from = folders.firstIndex(where: { $0.key == key }),
              folders.indices.contains(index), from != index else { return false }
        let entry = folders.remove(at: from)
        folders.insert(entry, at: index)
        return true
    }
}

public enum ChannelKind: String, Sendable, Hashable, Codable {
    case category, text, announcement, forum, media, voice, stage
    /// Forum and media channels hold posts (threads) instead of messages of their own.
    public var holdsPosts: Bool { self == .forum || self == .media }
    /// Voice and stage channels carry a text chat of their own (a stage's sits under its stage
    /// panel), so they take messages too.
    public var isMessageable: Bool { self == .text || self == .announcement || self == .stage || self == .voice }
}

public enum ThreadChannelKind: UInt32, Hashable, Sendable {
    case announcement = 10, `public` = 11, `private` = 12
}

/// One screen share in a voice channel. The key addresses its preview image.
public struct ChannelLiveStream: Hashable, Sendable {
    public var user: Snowflake
    public var key: String
    public init(user: Snowflake, key: String) {
        self.user = user
        self.key = key
    }
}

public struct Channel: Identifiable, Hashable, Sendable {
    public var threadKind: ThreadChannelKind? = nil
    public var threadArchived: Bool? = nil
    /// Whether the signed-in account is a member of this thread. Only threads carry it; the
    /// gateway reports membership for the current account alone.
    public var isThreadMember: Bool = false
    /// Closed to `@everyone`, so its icon carries a lock. False also when that is not known.
    public var isPrivate: Bool = false
    /// Whether the thread is locked. Nil means the response did not say.
    public var threadLocked: Bool? = nil
    /// Who started the thread, when the response says.
    public var threadOwnerID: Snowflake? = nil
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
    /// Per-user send cooldown in seconds. Zero means slowmode is off.
    public var slowmode: Int
    public var latestMessageID: Snowflake? = nil
    /// Discord's reply count for a thread. Nil means the response did not supply it.
    public var threadReplyCount: UInt32? = nil
    /// The forum tags applied to a post. Empty for every channel that is not a forum post.
    public var appliedTags: [Snowflake] = []
    /// The RTP region a voice or stage channel is pinned to. Nil means Discord picks the
    /// closest region for each call.
    public var rtcRegion: String? = nil
    /// When this voice channel's current session started. Nil means the channel is empty or
    /// Discord has not said, so there is no call to time.
    public var voiceStartTime: Date? = nil
    /// The line shown under this voice channel. Nil means no status is set, so the
    /// sidebar draws nothing.
    public var voiceStatus: String? = nil
    /// Screen shares running in this voice channel, for the sidebar's LIVE badge.
    public var liveStreams: [ChannelLiveStream] = []
    public init(id: Snowflake, guildID: Snowflake, name: String, kind: ChannelKind, parentID: Snowflake? = nil, position: Int, topic: String? = nil, hasUnread: Bool = false, mentionCount: Int = 0, isNSFW: Bool = false, slowmode: Int = 0, threadKind: ThreadChannelKind? = nil, threadArchived: Bool? = nil, appliedTags: [Snowflake] = [], rtcRegion: String? = nil, voiceStartTime: Date? = nil, voiceStatus: String? = nil) {
        self.threadKind = threadKind; self.threadArchived = threadArchived
        self.id = id; self.guildID = guildID; self.name = name; self.kind = kind; self.parentID = parentID
        self.position = position; self.topic = topic; self.hasUnread = hasUnread; self.mentionCount = mentionCount
        self.isNSFW = isNSFW; self.slowmode = slowmode; self.appliedTags = appliedTags
        self.rtcRegion = rtcRegion
        self.voiceStartTime = voiceStartTime
        self.voiceStatus = voiceStatus
    }
}

/// One announcement channel followed into a target channel through a webhook.
public struct FollowedChannel: Identifiable, Hashable, Sendable {
    public var id: Snowflake { channelID }
    public var channelID: Snowflake
    public var webhookID: Snowflake
    public init(channelID: Snowflake, webhookID: Snowflake) {
        self.channelID = channelID; self.webhookID = webhookID
    }
}

/// One channel that follows an announcement channel. The webhook id is what undoes the follow.
public struct ChannelFollower: Identifiable, Hashable, Sendable {
    public var id: Snowflake { webhookID }
    /// The webhook that republishes into the follower channel.
    public var webhookID: Snowflake
    /// The channel the announcement is republished into, or nil when the payload omits it.
    public var channelID: Snowflake?
    /// The guild the follower channel belongs to, or nil when the payload omits it.
    public var guildID: Snowflake?
    /// The webhook name, or nil when the payload omits it.
    public var name: String?

    public init(webhookID: Snowflake, channelID: Snowflake? = nil, guildID: Snowflake? = nil,
                name: String? = nil) {
        self.webhookID = webhookID; self.channelID = channelID
        self.guildID = guildID; self.name = name
    }
}

extension Channel {
    /// The order Discord lists channels in: voice and stage channels after the others, then by
    /// position, then by id. Positions repeat (text and voice channels are numbered separately),
    /// so sorting by position alone leaves ties to whatever order the list arrived in.
    static func listedBefore(_ a: Channel, _ b: Channel) -> Bool {
        (a.kind.isVoiceLike ? 1 : 0, a.position, a.id) < (b.kind.isVoiceLike ? 1 : 0, b.position, b.id)
    }
}

extension ChannelKind {
    var isVoiceLike: Bool { self == .voice || self == .stage }
}

/// DM or group DM.
public struct PrivateChannel: Identifiable, Hashable, Sendable {
    public let id: Snowflake
    public var recipients: [User]
    public var name: String?
    public var hasUnread: Bool
    public var mentionCount: Int
    public var latestMessageID: Snowflake? = nil
    public var iconURL: URL?
    public var isMessageRequest: Bool
    private let hasGroupType: Bool
    public init(id: Snowflake, recipients: [User], name: String? = nil, hasUnread: Bool = false, mentionCount: Int = 0,
                isGroup: Bool = false, iconURL: URL? = nil, isMessageRequest: Bool = false) {
        self.id = id; self.recipients = recipients; self.name = name; self.hasUnread = hasUnread; self.mentionCount = mentionCount
        self.hasGroupType = isGroup
        self.iconURL = iconURL
        self.isMessageRequest = isMessageRequest
    }
    public var isGroup: Bool { hasGroupType || recipients.count > 1 }
    public var displayName: String { name ?? recipients.map(\.displayName).joined(separator: ", ") }
}

/// One live direct-message call. A guild voice channel is described by its voice states
/// alone; a private call is announced by its own event, which is the only place the ringing
/// list appears.
public struct DiscordCall: Identifiable, Hashable, Sendable {
    public var id: Snowflake { channelID }
    public var channelID: Snowflake
    /// Users Discord is ringing, in the order it named them.
    public var ringing: [Snowflake]
    /// Discord reports a call it cannot describe, such as one in a channel this account may
    /// no longer see.
    public var unavailable: Bool
    public init(channelID: Snowflake, ringing: [Snowflake] = [], unavailable: Bool = false) {
        self.channelID = channelID; self.ringing = ringing; self.unavailable = unavailable
    }
    /// Whether this account is one of the users being rung.
    public func isRinging(_ user: Snowflake) -> Bool { ringing.contains(user) }
}

/// One emoji burst somebody sent into a voice channel. A burst is drawn once and never
/// stored, so this value only ever arrives from the gateway.
public struct VoiceChannelEffect: Identifiable, Hashable, Sendable {
    /// A burst has no id of its own, so the channel and a local counter identify it.
    public let id: UUID
    public var channelID: Snowflake
    public var userID: Snowflake
    /// A custom emoji's id, or nil for a unicode one.
    public var emojiID: Snowflake?
    /// A unicode emoji's name, or nil for a custom one.
    public var emojiName: String?
    public var animationType: UInt8
    public var animationID: UInt32
    /// The soundboard sound the burst carried, if any.
    public var soundID: Snowflake?
    public var soundVolume: Double?

    public init(id: UUID = UUID(), channelID: Snowflake, userID: Snowflake,
                emojiID: Snowflake? = nil, emojiName: String? = nil,
                animationType: UInt8 = 1, animationID: UInt32 = 0,
                soundID: Snowflake? = nil, soundVolume: Double? = nil) {
        self.id = id
        self.channelID = channelID
        self.userID = userID
        self.emojiID = emojiID
        self.emojiName = emojiName
        self.animationType = animationType
        self.animationID = animationID
        self.soundID = soundID
        self.soundVolume = soundVolume
    }

    /// What to draw: a custom emoji renders from its id, a unicode one is already text.
    public var display: String { emojiName ?? "" }
    public var isCustom: Bool { emojiID != nil }
}

/// A bounded incoming-message notification from the core.
public struct IncomingNotification: Hashable, Sendable {
    public var channel: Snowflake
    public var message: Snowflake
    public var guild: Snowflake?
    public var authorID: Snowflake
    public var authorName: String
    public var content: String
    public var mentionsMe: Bool
    public var desktopEligible: Bool
    /// By name, and not only as part of everyone or of a role.
    public var mentionsDirectly: Bool
    /// Pinged everyone or a role in a place the account muted, or whose pings it suppressed.
    public var isQuiet: Bool
    public var isDM: Bool
    /// The account this notification belongs to, stamped when it is delivered so an
    /// action can never be applied as a different account after a switch.
    public var account: Snowflake?
    public init(channel: Snowflake, message: Snowflake, guild: Snowflake?, authorID: Snowflake,
                authorName: String, content: String, mentionsMe: Bool, isDM: Bool, desktopEligible: Bool = true,
                mentionsDirectly: Bool = false, isQuiet: Bool = false,
                account: Snowflake? = nil) {
        self.channel = channel; self.message = message; self.guild = guild; self.authorID = authorID
        self.authorName = authorName; self.content = content; self.mentionsMe = mentionsMe; self.isDM = isDM
        self.desktopEligible = desktopEligible
        self.mentionsDirectly = mentionsDirectly; self.isQuiet = isQuiet
        self.account = account
    }
}

/// One entry of a guild's ban list.
public struct GuildBan: Identifiable, Hashable, Sendable {
    public var id: Snowflake { user.id }
    public var user: User
    public var reason: String?
    public init(user: User, reason: String?) {
        self.user = user; self.reason = reason
    }
}

/// How rare a badge is. Discord sends a number, so the cases carry the wire value.
public enum BadgeRarity: UInt8, CaseIterable, Hashable, Sendable {
    case common = 1, rare = 2, epic = 3, mythic = 5

    public var title: String {
        switch self {
        case .common: LocalizedString.string("badges.rarity.common")
        case .epic: LocalizedString.string("badges.rarity.epic")
        case .rare: LocalizedString.string("badges.rarity.rare")
        case .mythic: LocalizedString.string("badges.rarity.mythic")
        }
    }
}

/// One badge from a user's badge catalog. The catalog is unofficial, so every field except
/// the id is optional.
public struct UserBadge: Identifiable, Hashable, Sendable {
    public var id: UInt32 { badgeID }
    public var badgeID: UInt32
    public var name: String?
    public var description: String?
    /// Whether the account has earned it. A catalog also lists badges it does not own.
    public var owned: Bool
    public var hidden: Bool
    public var isEarnable: Bool
    public var iconURL: URL?
    public var rarity: BadgeRarity?
    public var currentTier: String?
    public var nextTier: String?
    public var infoLabel: String?
    /// Every level of a tiered badge, lowest first.
    public var tiers: [BadgeTier]
    public var progress: BadgeProgress?
    public var obtainedAt: Date?
    public init(badgeID: UInt32, name: String? = nil, description: String? = nil,
                owned: Bool = false, hidden: Bool = false, isEarnable: Bool = false,
                iconURL: URL? = nil, rarity: BadgeRarity? = nil, currentTier: String? = nil,
                nextTier: String? = nil, infoLabel: String? = nil, tiers: [BadgeTier] = [],
                progress: BadgeProgress? = nil, obtainedAt: Date? = nil) {
        self.badgeID = badgeID; self.name = name; self.description = description
        self.owned = owned; self.hidden = hidden; self.isEarnable = isEarnable
        self.iconURL = iconURL; self.rarity = rarity; self.currentTier = currentTier
        self.nextTier = nextTier; self.infoLabel = infoLabel
        self.tiers = tiers; self.progress = progress; self.obtainedAt = obtainedAt
    }

    /// Discord profile headers show up to six visible, earned badges in catalog order.
    static func profileBadges(_ catalog: [Self]) -> [Self] {
        Array(catalog.lazy.filter { $0.owned && !$0.hidden }.prefix(6))
    }

    /// What a badge row reads: its name, then its tier, then its id as a last resort.
    public var title: String {
        if let name, !name.isEmpty { return name }
        if let currentTier, !currentTier.isEmpty { return currentTier }
        return String(badgeID)
    }
}

/// One level of a tiered badge.
public struct BadgeTier: Identifiable, Hashable, Sendable {
    public var id: String { key }
    public var key: String
    public var name: String?
    public var iconURL: URL?
    public var milestone: String?
    public init(key: String, name: String? = nil, iconURL: URL? = nil, milestone: String? = nil) {
        self.key = key; self.name = name; self.iconURL = iconURL; self.milestone = milestone
    }
}

/// The count toward a badge's next tier.
public struct BadgeProgress: Hashable, Sendable {
    public var current: Double
    public var threshold: Double
    public var label: String?
    public init(current: Double, threshold: Double, label: String? = nil) {
        self.current = current; self.threshold = threshold; self.label = label
    }
    /// 0...1 of the way to `threshold`.
    public var fraction: Double { threshold > 0 ? min(1, max(0, current / threshold)) : 0 }
}

/// The account's own badge display settings: the visible order and the hidden set. Both
/// lists carry catalog numbers, and a badge appears in at most one of them.
public struct BadgeSettings: Hashable, Sendable {
    public var order: [UInt32]
    public var hidden: [UInt32]
    public init(order: [UInt32] = [], hidden: [UInt32] = []) {
        self.order = order; self.hidden = hidden
    }

    /// Staff is pinned first and Nitro tenure cannot be hidden, so neither is editable.
    public static func isFixed(_ badge: UInt32) -> Bool { badge == 22 || badge == 1 }

    public func isHidden(_ badge: UInt32) -> Bool { hidden.contains(badge) }

    /// Hides or shows one badge. A fixed badge is left alone, and hiding removes it from the
    /// visible order so the two lists never overlap.
    public mutating func setHidden(_ badge: UInt32, _ value: Bool) {
        guard !Self.isFixed(badge) else { return }
        if value {
            order.removeAll { $0 == badge }
            if !hidden.contains(badge) { hidden.append(badge) }
        } else {
            guard hidden.contains(badge) else { return }
            hidden.removeAll { $0 == badge }
            order.append(badge)
        }
    }

    /// Moves one badge within the visible order. A badge that is not in the order is left
    /// alone, and the target index is clamped.
    public mutating func move(_ badge: UInt32, to index: Int) {
        guard let from = order.firstIndex(of: badge) else { return }
        let moved = order.remove(at: from)
        order.insert(moved, at: min(max(index, 0), order.count))
    }

    /// The order a badge row should render: the stored order first, then any owned badge the
    /// settings do not mention yet, so a newly earned badge still shows up.
    public func displayOrder(owned: [UInt32]) -> [UInt32] {
        let known = order.filter { owned.contains($0) && !hidden.contains($0) }
        let rest = owned.filter { !known.contains($0) && !hidden.contains($0) }
        return known + rest
    }
}

/// One badge on a guild profile, e.g. "Community" or "Verified".
public struct GuildProfileTrait: Identifiable, Hashable, Sendable {
    public var id: Int { Int(position) }
    public var label: String
    public var emojiName: String?
    public var emojiID: Snowflake?
    public var emojiAnimated: Bool
    public var position: UInt8
    public init(label: String, emojiName: String? = nil, emojiID: Snowflake? = nil,
                emojiAnimated: Bool = false, position: UInt8 = 0) {
        self.label = label; self.emojiName = emojiName; self.emojiID = emojiID
        self.emojiAnimated = emojiAnimated; self.position = position
    }
}

/// The public card of a guild: its description, brand colour, badges and counts. This is a
/// different resource from the guild settings object, so it is fetched on demand.
public struct GuildProfile: Hashable, Sendable {
    public var id: Snowflake
    public var name: String
    public var iconHash: String?
    public var description: String?
    /// `0xRRGGBB`, decoded from the `#rrggbb` string Discord sends.
    public var brandColor: UInt32?
    public var traits: [GuildProfileTrait]
    public var onlineCount: Int?
    public var memberCount: Int?
    public init(id: Snowflake, name: String, iconHash: String? = nil, description: String? = nil,
                brandColor: UInt32? = nil, traits: [GuildProfileTrait] = [],
                onlineCount: Int? = nil, memberCount: Int? = nil) {
        self.id = id; self.name = name; self.iconHash = iconHash
        self.description = description; self.brandColor = brandColor
        self.traits = traits; self.onlineCount = onlineCount; self.memberCount = memberCount
    }
}

/// How a member search orders its results. Discord's `sort` field is a number, so the
/// cases carry the wire value rather than a name.
public enum MemberSearchSort: Int, CaseIterable, Hashable, Sendable {
    /// Discord's default: closest match first.
    case relevance = 1
    case joinedAt = 2
    case joinedAtDescending = 3
    case username = 4

    public var title: String {
        switch self {
        case .relevance: LocalizedString.string("members.search.sort.relevance")
        case .joinedAt: LocalizedString.string("members.search.sort.joinedAt")
        case .joinedAtDescending: LocalizedString.string("members.search.sort.joinedAtDescending")
        case .username: LocalizedString.string("members.search.sort.username")
        }
    }
}

/// The filters `POST /guilds/{guild}/members-search` accepts. An empty `query` means no
/// name filter and an empty `roleIDs` means no role filter, so an all-default value lists
/// the whole guild.
public struct MemberSearchFilter: Hashable, Sendable {
    public var query: String
    public var roleIDs: [Snowflake]
    /// Only members who joined at or after this instant.
    public var joinedAfter: Date?
    public var sort: MemberSearchSort
    /// Pagination cursor: the last member of the previous page.
    public var after: MemberSearchCursor?

    public init(query: String = "", roleIDs: [Snowflake] = [], joinedAfter: Date? = nil,
                sort: MemberSearchSort = .relevance, after: MemberSearchCursor? = nil) {
        self.query = query
        self.roleIDs = roleIDs
        self.joinedAfter = joinedAfter
        self.sort = sort
        self.after = after
    }

    /// A filter that only narrows by role, which is what the roles sheet asks for.
    public static func holding(_ role: Snowflake) -> MemberSearchFilter {
        MemberSearchFilter(roleIDs: [role])
    }

    public var isEmpty: Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && roleIDs.isEmpty && joinedAfter == nil
    }
}

/// Where the next page of a member search starts. Discord needs both halves, so they
/// travel together.
public struct MemberSearchCursor: Hashable, Sendable {
    public var userID: Snowflake
    public var joinedAt: Date
    public init(userID: Snowflake, joinedAt: Date) {
        self.userID = userID; self.joinedAt = joinedAt
    }
}

/// One page of a member search. `total` counts every match, not just this page.
public struct MemberSearchPage: Hashable, Sendable {
    public var members: [Member]
    public var total: Int
    public var next: MemberSearchCursor?
    public init(members: [Member], total: Int, next: MemberSearchCursor? = nil) {
        self.members = members; self.total = total; self.next = next
    }

    public static let empty = MemberSearchPage(members: [], total: 0)
    public var hasMore: Bool { next != nil }
}

/// One field an audit log entry changed. Both sides are already rendered as text;
/// a nil `oldValue` means the field was created and a nil `newValue` that it was
/// removed.
public struct AuditLogChange: Hashable, Sendable {
    public var key: String
    public var oldValue: String?
    public var newValue: String?
    public init(key: String, oldValue: String? = nil, newValue: String? = nil) {
        self.key = key; self.oldValue = oldValue; self.newValue = newValue
    }
}

/// One guild audit log entry. `changes` holds the per-field diff and `options` the
/// raw JSON object Discord attaches to a few actions, such as a bulk delete.
public struct AuditLogEntry: Identifiable, Hashable, Sendable {
    public var id: Snowflake
    public var actionType: UInt64
    public var userID: Snowflake?
    public var targetID: String?
    public var reason: String?
    public var changes: [AuditLogChange]
    public var options: String?
    public init(id: Snowflake, actionType: UInt64, userID: Snowflake?, targetID: String?, reason: String?,
                changes: [AuditLogChange] = [], options: String? = nil) {
        self.id = id; self.actionType = actionType; self.userID = userID
        self.targetID = targetID; self.reason = reason
        self.changes = changes; self.options = options
    }

    /// Discord snowflakes encode the creation time in the high bits.
    public var timestamp: Date {
        Date(timeIntervalSince1970: Double((id >> 22) + 1_420_070_400_000) / 1000)
    }
}

/// The audit log's server-side filters. Every field is optional and an absent one is left
/// out of the query rather than sent empty. `before` with `after` asks for the entries
/// between the two ids.
public struct AuditLogFilter: Hashable, Sendable {
    public var userID: Snowflake?
    public var actionType: UInt64?
    public var before: Snowflake?
    public var after: Snowflake?
    public init(userID: Snowflake? = nil, actionType: UInt64? = nil,
                before: Snowflake? = nil, after: Snowflake? = nil) {
        self.userID = userID; self.actionType = actionType
        self.before = before; self.after = after
    }
    /// True when nothing is filtered, so the viewer can say so instead of implying a filter.
    public var isEmpty: Bool {
        userID == nil && actionType == nil && before == nil && after == nil
    }
    /// The same filter with a different page cursor, keeping the actor and action.
    public func paging(before: Snowflake?) -> AuditLogFilter {
        AuditLogFilter(userID: userID, actionType: actionType, before: before, after: after)
    }
}

/// One page of the audit log plus the users it references.
public struct AuditLogPage: Hashable, Sendable {
    public var entries: [AuditLogEntry]
    public var users: [User]
    public init(entries: [AuditLogEntry], users: [User]) {
        self.entries = entries; self.users = users
    }
}

/// A resolved invite. Counts and inviter are optional because Discord omits them
/// for expired or partially visible invites.
public struct InvitePreview: Hashable, Sendable {
    public var code: String
    public var guildID: Snowflake?
    public var guildName: String?
    public var guildIconURL: URL?
    public var guildDescription: String?
    public var channelID: Snowflake?
    public var channelName: String?
    public var inviter: User?
    public var memberCount: Int?
    public var presenceCount: Int?
    public var expiresAt: Date?
    public init(code: String, guildID: Snowflake? = nil, guildName: String? = nil, guildIconURL: URL? = nil,
                guildDescription: String? = nil, channelID: Snowflake? = nil, channelName: String? = nil,
                inviter: User? = nil, memberCount: Int? = nil, presenceCount: Int? = nil, expiresAt: Date? = nil) {
        self.code = code; self.guildID = guildID; self.guildName = guildName; self.guildIconURL = guildIconURL
        self.guildDescription = guildDescription; self.channelID = channelID; self.channelName = channelName
        self.inviter = inviter; self.memberCount = memberCount; self.presenceCount = presenceCount; self.expiresAt = expiresAt
    }
}

public struct JoinedGuild: Hashable, Sendable {
    public var id: Snowflake
    public var name: String
    public init(id: Snowflake, name: String) { self.id = id; self.name = name }
}

public struct MutualGuild: Hashable, Sendable {
    public var id: Snowflake
    public var name: String?
    public var nick: String?
    public init(id: Snowflake, name: String? = nil, nick: String? = nil) { self.id = id; self.name = name; self.nick = nick }
}

public struct ConnectedAccount: Hashable, Sendable {
    public var kind: String
    public var id: String
    public var name: String?
    public var verified: Bool
    public init(kind: String, id: String, name: String? = nil, verified: Bool = false) {
        self.kind = kind; self.id = id; self.name = name; self.verified = verified
    }
}

/// Full profile fetched on demand; the account projection only carries names and avatars.
/// One layer of a profile effect, positioned on a 450 x 880 canvas.
public struct ProfileEffectLayer: Hashable, Sendable {
    /// The layer artwork.
    public var url: URL
    /// Paint order; a lower value is painted first.
    public var z: Int
    public var startMilliseconds: Int
    public var durationMilliseconds: Int
    public var loopDelayMilliseconds: Int
    public var isLooping: Bool
    public var x: Int
    public var y: Int
    /// The authored size, or nil when the layer omits it.
    public var width: Int?
    public var height: Int?

    public init(url: URL, z: Int, startMilliseconds: Int = 0, durationMilliseconds: Int = 0,
                loopDelayMilliseconds: Int = 0, isLooping: Bool = false, x: Int = 0, y: Int = 0,
                width: Int? = nil, height: Int? = nil) {
        self.url = url; self.z = z; self.startMilliseconds = startMilliseconds
        self.durationMilliseconds = durationMilliseconds
        self.loopDelayMilliseconds = loopDelayMilliseconds; self.isLooping = isLooping
        self.x = x; self.y = y; self.width = width; self.height = height
    }
}

/// What one frame layer draws.
public enum FrameLayerKind: String, Hashable, Sendable {
    /// Pinned to the top or bottom edge, overflowing outward.
    case staple
    /// Spans the card height, aligned by its anchor.
    case rail
    /// Tiled down the full card height.
    case border
}

/// Where a frame layer sits vertically.
public enum FrameAnchor: String, Hashable, Sendable {
    case top
    case bottom
    case center
}

/// One decoration piece of a profile frame.
public struct ProfileFrameLayer: Hashable, Sendable {
    /// The catalog layer id, which also names its artwork.
    public var id: Snowflake
    public var kind: FrameLayerKind
    /// Front layers cover the card; back layers sit behind it.
    public var isFront: Bool
    public var anchor: FrameAnchor
    /// Whether the layer stretches with the card width.
    public var isResponsive: Bool

    public init(id: Snowflake, kind: FrameLayerKind, isFront: Bool,
                anchor: FrameAnchor = .center, isResponsive: Bool = false) {
        self.id = id; self.kind = kind; self.isFront = isFront
        self.anchor = anchor; self.isResponsive = isResponsive
    }
}

/// One equipped profile frame: the decoration drawn around a profile card.
public struct ProfileFrame: Hashable, Sendable {
    public var sku: Snowflake
    /// The catalog label, empty when the product omits one.
    public var label: String
    /// The card width the layer geometry is authored for.
    public var innerWidth: Int
    /// How far the decoration reaches beyond the card, in authored units.
    public var overflowTop: Int
    public var overflowBottom: Int
    public var overflowHorizontal: Int
    public var layers: [ProfileFrameLayer]

    public init(sku: Snowflake, label: String = "", innerWidth: Int = 1200,
                overflowTop: Int = 0, overflowBottom: Int = 0, overflowHorizontal: Int = 0,
                layers: [ProfileFrameLayer] = []) {
        self.sku = sku; self.label = label; self.innerWidth = innerWidth
        self.overflowTop = overflowTop; self.overflowBottom = overflowBottom
        self.overflowHorizontal = overflowHorizontal; self.layers = layers
    }

    /// The overflow beyond a card `width` points wide: top, bottom and each side.
    public func overflow(forWidth width: CGFloat) -> (top: CGFloat, bottom: CGFloat, side: CGFloat) {
        let scale = width / CGFloat(max(1, innerWidth))
        return (CGFloat(overflowTop) * scale, CGFloat(overflowBottom) * scale,
                CGFloat(overflowHorizontal) * scale)
    }

    /// The layers that sit behind the card, in catalog order.
    public var backLayers: [ProfileFrameLayer] { layers.filter { !$0.isFront } }
    /// The layers that cover the card, in catalog order.
    public var frontLayers: [ProfileFrameLayer] { layers.filter(\.isFront) }
}

/// One equipped profile effect: the layers to paint, ordered back to front.
public struct ProfileEffect: Hashable, Sendable {
    public var sku: Snowflake
    public var layers: [ProfileEffectLayer]
    /// The canvas the layers are authored on.
    public static let canvas = CGSize(width: 450, height: 880)

    public init(sku: Snowflake, layers: [ProfileEffectLayer]) {
        self.sku = sku; self.layers = layers
    }
}

public struct UserProfile: Hashable, Sendable {
    public var user: User
    public var bio: String?
    public var pronouns: String?
    public var accentColor: UInt32?
    public var bannerURL: URL?
    public var guildID: Snowflake?
    public var guildName: String?
    public var guildNick: String?
    public var guildAvatarURL: URL?
    public var guildBio: String?
    public var guildRoleIDs: [Snowflake]
    public var mutualGuilds: [MutualGuild]
    public var mutualFriends: [User]
    public var mutualFriendsCount: Int?
    public var connectedAccounts: [ConnectedAccount]
    /// The profile effect SKU this profile has equipped, if any. The artwork is fetched
    /// separately, because the catalog is a second request.
    public var profileEffectSKU: Snowflake?
    /// The profile frame this user has equipped, or nil when they have none.
    public var profileFrameSKU: Snowflake?
    /// Nitro profile theme: primary (top) then accent (bottom) colour. Empty without a theme.
    public var themeColors: [UInt32]
    /// Profile Privacy withheld details from this viewer.
    public var isPrivate: Bool
    /// False when the response left a section out, which is not the same as it being empty.
    public var profileDetailsAvailable: Bool
    public var mutualsAvailable: Bool
    public var connectionsAvailable: Bool
    /// The game boards on the profile.
    public var boards: [ProfileBoard]
    /// Whether some part of the profile could not be loaded.
    public var isPartial: Bool { !profileDetailsAvailable || !mutualsAvailable || !connectionsAvailable }
    var displayBio: String? {
        [guildBio, bio].compactMap { $0 }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    public init(user: User, bio: String? = nil, pronouns: String? = nil, accentColor: UInt32? = nil,
                bannerURL: URL? = nil, guildID: Snowflake? = nil, guildName: String? = nil, guildNick: String? = nil,
                guildAvatarURL: URL? = nil, guildBio: String? = nil, guildRoleIDs: [Snowflake] = [],
                mutualGuilds: [MutualGuild] = [], mutualFriends: [User] = [], mutualFriendsCount: Int? = nil,
                connectedAccounts: [ConnectedAccount] = [], profileEffectSKU: Snowflake? = nil,
                profileFrameSKU: Snowflake? = nil, themeColors: [UInt32] = [],
                isPrivate: Bool = false, profileDetailsAvailable: Bool = true, mutualsAvailable: Bool = true,
                connectionsAvailable: Bool = true, boards: [ProfileBoard] = []) {
        self.user = user; self.bio = bio; self.pronouns = pronouns; self.accentColor = accentColor
        self.bannerURL = bannerURL; self.guildID = guildID; self.guildName = guildName; self.guildNick = guildNick
        self.guildAvatarURL = guildAvatarURL; self.guildBio = guildBio; self.guildRoleIDs = guildRoleIDs
        self.mutualGuilds = mutualGuilds; self.mutualFriends = mutualFriends
        self.mutualFriendsCount = mutualFriendsCount; self.connectedAccounts = connectedAccounts
        self.profileEffectSKU = profileEffectSKU
        self.profileFrameSKU = profileFrameSKU
        self.themeColors = themeColors
        self.isPrivate = isPrivate; self.profileDetailsAvailable = profileDetailsAvailable
        self.mutualsAvailable = mutualsAvailable; self.connectionsAvailable = connectionsAvailable
        self.boards = boards
    }
}

public struct CustomEmoji: Hashable, Sendable {
    public var id: Snowflake
    public var name: String
    public var animated: Bool
    public var url: URL?
    /// False once the guild lost the boost level; the picker shows it disabled.
    public var available: Bool
    /// A plugin's explanation of where this emoji came from, shown with its name.
    public var pluginNote: String? = nil
    public init(id: Snowflake, name: String, animated: Bool, url: URL?, available: Bool = true) {
        self.id = id; self.name = name; self.animated = animated; self.url = url; self.available = available
    }
    /// The `<:name:id>` or `<a:name:id>` token that sends this emoji.
    public var token: String { "<\(animated ? "a" : ""):\(name):\(id)>" }
}

public struct Reaction: Hashable, Sendable {
    /// Unicode emoji, or the custom emoji's name.
    public var emoji: String
    public var count: Int
    public var me: Bool
    /// Set for custom emoji.
    public var custom: CustomEmoji?
    public var burstCount: Int
    public var meBurst: Bool
    public init(emoji: String, count: Int, me: Bool, custom: CustomEmoji? = nil, burstCount: Int = 0, meBurst: Bool = false) {
        self.emoji = emoji; self.count = count; self.me = me; self.custom = custom; self.burstCount = burstCount; self.meBurst = meBurst
    }
    public var key: String { custom.map { "c\($0.id)" } ?? emoji }
    /// The key the account's emoji ranking uses for this reaction: a custom emoji's id, or
    /// the Unicode shortcode. Nil when the catalogue does not carry the glyph, so an
    /// unknown character is not recorded under a key nothing can draw.
    public var frecencyKey: String? {
        if let custom { return custom.id.description }
        return UnicodeEmoji.entry(for: emoji)?.name
    }
}

public struct Attachment: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case image, video, audio, voice, file }
    public let id: Snowflake
    public var filename: String
    public var width: Int?
    public var height: Int?
    public var placeholderHue: Double
    public var url: URL?
    public var proxyURL: URL?
    public var contentType: String?
    public var size: Int
    public var altText: String?
    public var isSpoiler: Bool
    public var isAnimated: Bool
    public var durationSecs: Double?
    public var waveform: [UInt8]
    public init(id: Snowflake, filename: String, width: Int?, height: Int?, placeholderHue: Double, url: URL? = nil, proxyURL: URL? = nil,
                contentType: String? = nil, size: Int = 0, altText: String? = nil, isSpoiler: Bool = false, isAnimated: Bool = false,
                durationSecs: Double? = nil, waveform: [UInt8] = []) {
        self.id = id; self.filename = filename; self.width = width; self.height = height; self.placeholderHue = placeholderHue
        self.url = url; self.proxyURL = proxyURL; self.contentType = contentType; self.size = size; self.altText = altText
        self.isSpoiler = isSpoiler; self.isAnimated = isAnimated; self.durationSecs = durationSecs; self.waveform = waveform
    }
    public var kind: Kind {
        let type = contentType?.lowercased() ?? ""
        let ext = (filename as NSString).pathExtension.lowercased()
        if durationSecs != nil && !waveform.isEmpty { return .voice }
        if type.hasPrefix("image/") || (type.isEmpty && ["png", "jpg", "jpeg", "gif", "webp", "heic", "avif"].contains(ext)) {
            return width != nil && height != nil ? .image : .file
        }
        if type.hasPrefix("video/") || (type.isEmpty && ["mp4", "mov", "webm", "m4v"].contains(ext)) { return width != nil && height != nil ? .video : .file }
        if type.hasPrefix("audio/") { return .audio }
        return .file
    }
    public var isImage: Bool { kind == .image }
}

/// Image, thumbnail or video of an embed.
public struct EmbedMedia: Hashable, Sendable {
    public var url: URL?
    public var proxyURL: URL?
    public var width: Int?
    public var height: Int?
    /// A moving picture, such as a GIF someone linked to.
    public var isAnimated: Bool
    public init(url: URL?, proxyURL: URL? = nil, width: Int? = nil, height: Int? = nil, isAnimated: Bool = false) {
        self.url = url; self.proxyURL = proxyURL; self.width = width; self.height = height; self.isAnimated = isAnimated
    }
    /// Discord-proxied URL when available (no third-party requests from the client).
    public var loadURL: URL? { proxyURL ?? url }
}

public struct EmbedField: Hashable, Sendable {
    public var name: String
    public var value: String
    public var inline: Bool
    public init(name: String, value: String, inline: Bool) { self.name = name; self.value = value; self.inline = inline }
}

public struct Embed: Hashable, Sendable {
    public var kind: String
    public var url: URL?
    public var title: String?
    public var description: String?
    public var color: UInt32?
    public var timestamp: Date?
    public var providerName: String?
    public var authorName: String?
    public var authorURL: URL?
    public var authorIconURL: URL?
    public var footerText: String?
    public var footerIconURL: URL?
    public var fields: [EmbedField]
    public var thumbnail: EmbedMedia?
    public var image: EmbedMedia?
    public var video: EmbedMedia?
    /// The audio file of an `audio` embed (a direct link to an audio file).
    public var audio: EmbedMedia?
    /// Images of embeds sharing this URL; two or more render as a grid.
    public var images: [EmbedMedia]
    public init(kind: String = "rich", url: URL? = nil, title: String? = nil, description: String? = nil, color: UInt32? = nil, timestamp: Date? = nil,
                providerName: String? = nil, authorName: String? = nil, authorURL: URL? = nil, authorIconURL: URL? = nil, footerText: String? = nil,
                footerIconURL: URL? = nil, fields: [EmbedField] = [], thumbnail: EmbedMedia? = nil, image: EmbedMedia? = nil, video: EmbedMedia? = nil, audio: EmbedMedia? = nil, images: [EmbedMedia]? = nil) {
        self.kind = kind; self.url = url; self.title = title; self.description = description; self.color = color; self.timestamp = timestamp
        self.providerName = providerName; self.authorName = authorName; self.authorURL = authorURL; self.authorIconURL = authorIconURL
        self.footerText = footerText; self.footerIconURL = footerIconURL; self.fields = fields; self.thumbnail = thumbnail; self.image = image
        self.video = video; self.audio = audio; self.images = images ?? (image.map { [$0] } ?? [])
    }
}

public struct Sticker: Hashable, Sendable, Identifiable {
    public enum Format: Int, Sendable { case png = 1, apng = 2, lottie = 3, gif = 4, unknown = 0 }
    public var id: Snowflake
    public var name: String
    public var format: Format
    public var url: URL?
    /// Empty when the transport did not report one.
    public var description: String
    /// Comma-separated search tags. Discord requires at least one.
    public var tags: String
    /// A plugin's explanation of where this sticker came from, shown with its name.
    public var pluginNote: String? = nil
    public init(id: Snowflake, name: String, format: Format, url: URL?, description: String = "", tags: String = "") {
        self.id = id; self.name = name; self.format = format; self.url = url
        self.description = description; self.tags = tags
    }
}

/// One global sticker pack. Packs are not tied to a guild, so they are the only stickers a
/// direct message can send.
public struct StickerPack: Hashable, Sendable, Identifiable {
    public var id: Snowflake
    public var name: String
    /// Empty when the pack has no description.
    public var description: String
    public var stickers: [Sticker]
    public init(id: Snowflake, name: String, description: String = "", stickers: [Sticker] = []) {
        self.id = id; self.name = name; self.description = description; self.stickers = stickers
    }
}

/// One guild AutoModeration rule, projected for the rules sheet. The core's FFI record
/// stays behind the service boundary.
public struct AutoModRule: Identifiable, Hashable, Sendable {
    /// What fires the rule.
    public enum EventType: UInt8, Sendable {
        case messageSend = 1
        case memberUpdate = 2
        /// A kind this build does not know, so an unknown rule still lists.
        case unknown = 0

        public var title: String {
            switch self {
            case .messageSend: LocalizedString.string("members.automod.eventMessageSend")
            case .memberUpdate: LocalizedString.string("members.automod.eventMemberUpdate")
            case .unknown: LocalizedString.string("members.automod.eventUnknown")
            }
        }
    }

    /// What the rule matches.
    public enum TriggerType: UInt8, Sendable {
        case keyword = 1
        case spam = 3
        case keywordPreset = 4
        case mentionSpam = 5
        case memberProfile = 6
        /// A kind this build does not know, so an unknown rule still lists.
        case unknown = 0

        public var title: String {
            switch self {
            case .keyword: LocalizedString.string("members.automod.trigger.keyword")
            case .spam: LocalizedString.string("members.automod.trigger.spam")
            case .keywordPreset: LocalizedString.string("members.automod.trigger.keywordPreset")
            case .mentionSpam: LocalizedString.string("members.automod.trigger.mentionSpam")
            case .memberProfile: LocalizedString.string("members.automod.trigger.memberProfile")
            case .unknown: LocalizedString.string("members.automod.trigger.unknown")
            }
        }
    }

    public var id: Snowflake
    public var name: String
    public var enabled: Bool
    public var eventType: EventType
    public var triggerType: TriggerType
    /// How many keyword, regex or preset entries the trigger carries.
    public var keywordCount: Int
    /// The mention cap a mention-spam rule enforces, nil for every other trigger.
    public var mentionLimit: Int?
    /// The catalog key for each action, in the order the core reported them. A value with no
    /// catalog entry reads back unchanged.
    private var actionKeys: [String]
    /// One title per action, resolved through the catalog on every read so the titles follow
    /// the app's locale rather than the launch locale.
    public var actionTitles: [String] { actionKeys.map(LocalizedString.string) }
    public var exemptRoleCount: Int
    public var exemptChannelCount: Int

    public init(id: Snowflake, name: String, enabled: Bool, eventType: EventType, triggerType: TriggerType,
                keywordCount: Int = 0, mentionLimit: Int? = nil, actionTitles: [String] = [],
                exemptRoleCount: Int = 0, exemptChannelCount: Int = 0) {
        self.id = id; self.name = name; self.enabled = enabled
        self.eventType = eventType; self.triggerType = triggerType
        self.keywordCount = keywordCount; self.mentionLimit = mentionLimit
        self.actionKeys = actionTitles
        self.exemptRoleCount = exemptRoleCount; self.exemptChannelCount = exemptChannelCount
    }

    /// "3 keywords · Block message · 2 exempt roles", skipping the parts that do not apply.
    public var summary: String {
        var parts: [String] = []
        if keywordCount > 0 {
            parts.append(keywordCount == 1
                         ? LocalizedString.string("members.automod.summary.keywords.one")
                         : LocalizedString.string("members.automod.summary.keywords.other", keywordCount))
        }
        if let mentionLimit {
            parts.append(LocalizedString.string("members.automod.summary.mentionLimit", mentionLimit))
        }
        parts.append(contentsOf: actionTitles)
        if exemptRoleCount > 0 {
            parts.append(exemptRoleCount == 1
                         ? LocalizedString.string("members.automod.summary.exemptRoles.one")
                         : LocalizedString.string("members.automod.summary.exemptRoles.other", exemptRoleCount))
        }
        if exemptChannelCount > 0 {
            parts.append(exemptChannelCount == 1
                         ? LocalizedString.string("members.automod.summary.exemptChannels.one")
                         : LocalizedString.string("members.automod.summary.exemptChannels.other", exemptChannelCount))
        }
        return parts.joined(separator: " · ")
    }
}

/// A guild's discovery metadata, projected from the core's record. Discord omits the
/// browse fields for a guild that is not listed, so only the guild id is always present.
public struct GuildDiscovery: Hashable, Sendable {
    public var guildID: Snowflake
    public var primaryCategoryID: Snowflake?
    public var keywords: [String]
    public var emojiDiscoverable: Bool
    /// The core's custom-browse flag, which is what turns the browse listing on.
    public var customBrowseEnabled: Bool
    public var customBrowseDescription: String?
    public var customBrowsePrimaryColor: String?
    public var customBrowseSecondaryColor: String?
    public var customBrowseBanner: String?
    public var customBrowseEmoji: String?
    public var customBrowseEmojiID: Snowflake?
    public var customBrowseEmojiName: String?
    public var customBrowseEmojiAnimated: Bool

    public init(guildID: Snowflake, primaryCategoryID: Snowflake? = nil, keywords: [String] = [],
                emojiDiscoverable: Bool = false, customBrowseEnabled: Bool = false,
                customBrowseDescription: String? = nil, customBrowsePrimaryColor: String? = nil,
                customBrowseSecondaryColor: String? = nil, customBrowseBanner: String? = nil,
                customBrowseEmoji: String? = nil, customBrowseEmojiID: Snowflake? = nil,
                customBrowseEmojiName: String? = nil, customBrowseEmojiAnimated: Bool = false) {
        self.guildID = guildID; self.primaryCategoryID = primaryCategoryID
        self.keywords = keywords; self.emojiDiscoverable = emojiDiscoverable
        self.customBrowseEnabled = customBrowseEnabled
        self.customBrowseDescription = customBrowseDescription
        self.customBrowsePrimaryColor = customBrowsePrimaryColor
        self.customBrowseSecondaryColor = customBrowseSecondaryColor
        self.customBrowseBanner = customBrowseBanner
        self.customBrowseEmoji = customBrowseEmoji
        self.customBrowseEmojiID = customBrowseEmojiID
        self.customBrowseEmojiName = customBrowseEmojiName
        self.customBrowseEmojiAnimated = customBrowseEmojiAnimated
    }

    /// Whether the guild appears in the browse listing.
    public var isListed: Bool { customBrowseEnabled }
}

/// One discovery category. Category ids are small integers, not snowflakes.
public struct DiscoveryCategory: Identifiable, Hashable, Sendable {
    public var id: Snowflake
    public var name: String
    /// Whether this is the guild's primary category rather than one it also appears in.
    public var isPrimary: Bool

    public init(id: Snowflake, name: String, isPrimary: Bool = false) {
        self.id = id; self.name = name; self.isPrimary = isPrimary
    }
}

/// One guild as listed by a discovery category.
public struct DiscoveryGuild: Identifiable, Hashable, Sendable {
    public var id: Snowflake
    public var name: String
    /// The guild's icon hash, not a URL. The core reports the raw field.
    public var iconHash: String?
    public var description: String?
    public var memberCount: Int?
    public var presenceCount: Int?
    public var isVerified: Bool
    public var isPartnered: Bool
    public var primaryCategoryID: Snowflake?

    public init(id: Snowflake, name: String, iconHash: String? = nil, description: String? = nil,
                memberCount: Int? = nil, presenceCount: Int? = nil, isVerified: Bool = false,
                isPartnered: Bool = false, primaryCategoryID: Snowflake? = nil) {
        self.id = id; self.name = name; self.iconHash = iconHash; self.description = description
        self.memberCount = memberCount; self.presenceCount = presenceCount
        self.isVerified = isVerified; self.isPartnered = isPartnered
        self.primaryCategoryID = primaryCategoryID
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

    /// The first letters of up to three words, for the row's placeholder tile.
    public var initials: String {
        let words = name.split(separator: " ").filter { $0.first?.isLetter ?? false }
        return String(words.prefix(3).compactMap(\.first))
    }
}

/// One guild template, projected from the core's record. The role and channel lists stay
/// serialized JSON because the app never interprets them.
public struct GuildTemplate: Hashable, Sendable {
    public var code: String
    public var name: String
    public var description: String?
    /// How many servers have been created from this template.
    public var usageCount: Int
    public var creatorID: Snowflake
    /// Nil when the core reported a creation time this build cannot parse.
    public var createdAt: Date?
    /// The creation timestamp exactly as the core reported it, shown when `createdAt` is nil.
    public var rawCreatedAt: String
    /// The guild the template was made from.
    public var sourceGuildID: Snowflake
    /// Whether the template has unsynced changes. A flag the core does not report reads as false.
    public var isDirty: Bool
    public var rolesJSON: String
    public var channelsJSON: String

    public init(code: String, name: String, description: String? = nil, usageCount: Int = 0,
                creatorID: Snowflake = 0, createdAt: Date? = nil, rawCreatedAt: String = "",
                sourceGuildID: Snowflake = 0, isDirty: Bool = false,
                rolesJSON: String = "[]", channelsJSON: String = "[]") {
        self.code = code; self.name = name; self.description = description
        self.usageCount = usageCount; self.creatorID = creatorID
        self.createdAt = createdAt; self.rawCreatedAt = rawCreatedAt
        self.sourceGuildID = sourceGuildID; self.isDirty = isDirty
        self.rolesJSON = rolesJSON; self.channelsJSON = channelsJSON
    }

    /// "1 use" or "12 uses", so the row reads as a sentence.
    public var usageText: String {
        usageCount == 1
            ? LocalizedString.string("members.templates.usage.one")
            : LocalizedString.string("members.templates.usage.other", usageCount.localized)
    }
}

/// One server's settings, as the gateway and the settings route report them. A nil field
/// means the core has not reported that setting, so its control keeps its default.
public struct GuildSettings: Equatable, Sendable {
    public var id: Snowflake
    public var name: String
    public var ownerID: Snowflake?
    public var iconURL: URL?
    public var bannerURL: URL?
    public var splashURL: URL?
    public var description: String?
    /// 0 none, 1 low, 2 medium, 3 high, 4 highest.
    public var verificationLevel: UInt8?
    /// 0 all messages, 1 only mentions.
    public var defaultMessageNotifications: UInt8?
    /// 0 disabled, 1 members without roles, 2 all members.
    public var explicitContentFilter: UInt8?
    public var afkChannelID: Snowflake?
    public var afkTimeout: UInt32?
    public var systemChannelID: Snowflake?
    /// Bit 0 suppresses join notifications, bit 1 boost notifications.
    public var systemChannelFlags: UInt8?
    /// 0 none, 1 elevated.
    public var mfaLevel: UInt8?
    public var preferredLocale: String?
    public var features: [String]

    public init(id: Snowflake, name: String, ownerID: Snowflake? = nil, iconURL: URL? = nil,
                bannerURL: URL? = nil, splashURL: URL? = nil, description: String? = nil,
                verificationLevel: UInt8? = nil, defaultMessageNotifications: UInt8? = nil,
                explicitContentFilter: UInt8? = nil, afkChannelID: Snowflake? = nil,
                afkTimeout: UInt32? = nil, systemChannelID: Snowflake? = nil,
                systemChannelFlags: UInt8? = nil, mfaLevel: UInt8? = nil,
                preferredLocale: String? = nil, features: [String] = []) {
        self.id = id; self.name = name; self.ownerID = ownerID
        self.iconURL = iconURL; self.bannerURL = bannerURL; self.splashURL = splashURL
        self.description = description
        self.verificationLevel = verificationLevel
        self.defaultMessageNotifications = defaultMessageNotifications
        self.explicitContentFilter = explicitContentFilter
        self.afkChannelID = afkChannelID; self.afkTimeout = afkTimeout
        self.systemChannelID = systemChannelID; self.systemChannelFlags = systemChannelFlags
        self.mfaLevel = mfaLevel; self.preferredLocale = preferredLocale
        self.features = features
    }

    /// Whether the guild is a community server, which is what makes the welcome screen
    /// and discovery available.
    public var isCommunity: Bool { features.contains("COMMUNITY") }
}

/// One guild's vanity invite. `code` is nil for a guild that has never claimed one, which
/// is also what a guild without the VANITY_URL feature reports.
public struct GuildVanityURL: Equatable, Sendable {
    public var code: String?
    public var uses: UInt64
    public init(code: String? = nil, uses: UInt64 = 0) {
        self.code = code; self.uses = uses
    }

    /// The full invite link, or nil when no code is claimed.
    public var url: URL? {
        code.flatMap { URL(string: "https://discord.gg/\($0)") }
    }

    /// Whether the guild has a code, which is what gates the copy and clear controls.
    public var isClaimed: Bool { !(code ?? "").isEmpty }
}

/// The vanity-code shape the core enforces, mirrored here so the sheet can reject a code
/// before the round trip. Lowercase letters, digits and single inner hyphens, 3 to 32.
public enum GuildVanityValidation {
    public static let minimumLength = 3
    public static let maximumLength = 32

    /// Nil when the code is acceptable, otherwise the reason it is not.
    public static func codeError(_ code: String) -> String? {
        if code.isEmpty { return LocalizedString.string("members.settings.vanityCodeEmpty") }
        if code.count < minimumLength || code.count > maximumLength {
            return LocalizedString.string("members.settings.vanityCodeLength")
        }
        if code.hasPrefix("-") || code.hasSuffix("-") || code.contains("--") {
            return LocalizedString.string("members.settings.vanityCodeHyphen")
        }
        let allowed = code.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") }
        return allowed ? nil : LocalizedString.string("members.settings.vanityCodeCharacters")
    }
}

/// One server-settings update. Only the supplied fields change; the `clear` flags exist
/// because a doubly optional field cannot cross the FFI boundary.
public struct GuildSettingsPatch: Equatable, Sendable {
    public var name: String?
    /// A base64 data URI.
    public var icon: String?
    public var clearIcon: Bool
    public var banner: String?
    public var clearBanner: Bool
    public var splash: String?
    public var clearSplash: Bool
    public var description: String?
    public var clearDescription: Bool
    public var verificationLevel: UInt8?
    public var defaultMessageNotifications: UInt8?
    public var explicitContentFilter: UInt8?
    public var afkChannelID: Snowflake?
    public var clearAFKChannel: Bool
    public var afkTimeout: UInt32?
    public var systemChannelID: Snowflake?
    public var clearSystemChannel: Bool
    public var systemChannelFlags: UInt8?
    public var mfaLevel: UInt8?
    public var preferredLocale: String?

    public init(name: String? = nil, icon: String? = nil, clearIcon: Bool = false,
                banner: String? = nil, clearBanner: Bool = false,
                splash: String? = nil, clearSplash: Bool = false,
                description: String? = nil, clearDescription: Bool = false,
                verificationLevel: UInt8? = nil, defaultMessageNotifications: UInt8? = nil,
                explicitContentFilter: UInt8? = nil, afkChannelID: Snowflake? = nil,
                clearAFKChannel: Bool = false, afkTimeout: UInt32? = nil,
                systemChannelID: Snowflake? = nil, clearSystemChannel: Bool = false,
                systemChannelFlags: UInt8? = nil, mfaLevel: UInt8? = nil,
                preferredLocale: String? = nil) {
        self.name = name
        self.icon = icon; self.clearIcon = clearIcon
        self.banner = banner; self.clearBanner = clearBanner
        self.splash = splash; self.clearSplash = clearSplash
        self.description = description; self.clearDescription = clearDescription
        self.verificationLevel = verificationLevel
        self.defaultMessageNotifications = defaultMessageNotifications
        self.explicitContentFilter = explicitContentFilter
        self.afkChannelID = afkChannelID; self.clearAFKChannel = clearAFKChannel
        self.afkTimeout = afkTimeout
        self.systemChannelID = systemChannelID; self.clearSystemChannel = clearSystemChannel
        self.systemChannelFlags = systemChannelFlags
        self.mfaLevel = mfaLevel; self.preferredLocale = preferredLocale
    }

    /// True when the patch would change nothing, which the core rejects.
    public var isEmpty: Bool {
        name == nil && icon == nil && !clearIcon && banner == nil && !clearBanner
            && splash == nil && !clearSplash && description == nil && !clearDescription
            && verificationLevel == nil && defaultMessageNotifications == nil
            && explicitContentFilter == nil && afkChannelID == nil && !clearAFKChannel
            && afkTimeout == nil && systemChannelID == nil && !clearSystemChannel
            && systemChannelFlags == nil && mfaLevel == nil && preferredLocale == nil
    }
}

public struct ReplyPreview: Hashable, Sendable {
    public enum State: Hashable, Sendable { case present, deleted, unknown }
    public var messageID: Snowflake
    public var author: User
    public var excerpt: String
    public var state: State
    public var hasMedia: Bool
    public init(messageID: Snowflake, author: User, excerpt: String, state: State = .present, hasMedia: Bool = false) {
        self.messageID = messageID; self.author = author; self.excerpt = excerpt; self.state = state; self.hasMedia = hasMedia
    }
}

public struct Poll: Hashable, Sendable, Decodable {
    public struct Media: Hashable, Sendable, Decodable {
        public struct Emoji: Hashable, Sendable, Decodable { public var name: String? }
        public var text: String?
        public var emoji: Emoji?
    }
    public struct Answer: Hashable, Sendable, Decodable {
        public var answerID: UInt64
        public var media: Media
        enum CodingKeys: String, CodingKey { case answerID = "answer_id", media = "poll_media" }
    }
    public struct Count: Hashable, Sendable, Decodable {
        public var id: UInt64
        public var count: UInt64
        public var meVoted: Bool
        enum CodingKeys: String, CodingKey { case id, count, meVoted = "me_voted" }
    }
    public struct Results: Hashable, Sendable, Decodable {
        public var isFinalized: Bool
        public var answerCounts: [Count]
        enum CodingKeys: String, CodingKey { case isFinalized = "is_finalized", answerCounts = "answer_counts" }
    }
    public var question: Media
    public var answers: [Answer]
    public var expiry: String?
    public var allowMultiselect: Bool
    public var layoutType: UInt64
    public var results: Results?
    enum CodingKeys: String, CodingKey { case question, answers, expiry, results, allowMultiselect = "allow_multiselect", layoutType = "layout_type" }
    func count(for answer: Answer) -> Count? {
        guard let results else { return nil }
        return results.answerCounts.first { $0.id == answer.answerID }
            ?? Count(id: answer.answerID, count: 0, meVoted: false)
    }
}

/// Forwarded copy (`message_snapshots[0]`).
public struct ForwardedMessage: Hashable, Sendable {
    public var poll: Poll? = nil
    public var content: String
    public var timestamp: Date?
    public var attachments: [Attachment]
    public var embeds: [Embed]
    public var stickers: [Sticker]
    public init(content: String, timestamp: Date?, attachments: [Attachment] = [], embeds: [Embed] = [], stickers: [Sticker] = []) {
        self.content = content; self.timestamp = timestamp; self.attachments = attachments; self.embeds = embeds; self.stickers = stickers
    }
}

/// Resolved `<@id>` / `<@&id>` / `<#id>` token.
public struct MentionRef: Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case user, role, channel }
    public var kind: Kind
    public var id: Snowflake
    public var name: String
    public var color: UInt32?
    public init(kind: Kind, id: Snowflake, name: String, color: UInt32? = nil) { self.kind = kind; self.id = id; self.name = name; self.color = color }
}

public struct ComponentMedia: Hashable, Sendable {
    public var media: EmbedMedia
    public var altText: String?
    public var spoiler: Bool
    public init(media: EmbedMedia, altText: String? = nil, spoiler: Bool = false) { self.media = media; self.altText = altText; self.spoiler = spoiler }
}

/// One node of the Components v2 tree (pre-order, `parent` indexes the message's list).
public struct MessageComponent: Hashable, Sendable {
    public var parent: Int?
    public var kind: Int
    public var isAccessory: Bool
    public var content: String?
    public var accentColor: UInt32?
    public var spoiler: Bool
    public var media: [ComponentMedia]
    public var divider: Bool
    public var spacing: Int
    public var label: String?
    public var url: URL?
    public var style: Int
    public var attachmentIndex: Int?
    /// The id a button press or a select pick posts back. Nil for a link button.
    public var customID: String?
    /// The text a select shows when nothing is picked.
    public var placeholder: String?
    /// How many options a select requires and allows.
    public var minValues: Int?
    public var maxValues: Int?
    /// The choices a string select offers; empty for the guild-resolved kinds.
    public var options: [MessageSelectOption]
    /// The emoji a button or a select option shows.
    public var emoji: ComponentEmoji?
    /// True for a control the application disabled.
    public var disabled: Bool
    public init(parent: Int?, kind: Int, isAccessory: Bool = false, content: String? = nil, accentColor: UInt32? = nil, spoiler: Bool = false,
                media: [ComponentMedia] = [], divider: Bool = true, spacing: Int = 1, label: String? = nil, url: URL? = nil, style: Int = 0, attachmentIndex: Int? = nil,
                customID: String? = nil, placeholder: String? = nil, minValues: Int? = nil, maxValues: Int? = nil,
                options: [MessageSelectOption] = [], emoji: ComponentEmoji? = nil, disabled: Bool = false) {
        self.parent = parent; self.kind = kind; self.isAccessory = isAccessory; self.content = content; self.accentColor = accentColor
        self.spoiler = spoiler; self.media = media; self.divider = divider; self.spacing = spacing; self.label = label; self.url = url
        self.style = style; self.attachmentIndex = attachmentIndex
        self.customID = customID; self.placeholder = placeholder
        self.minValues = minValues; self.maxValues = maxValues; self.options = options; self.emoji = emoji
        self.disabled = disabled
    }
}

public enum DeliveryState: Hashable, Sendable { case sent, sending, failed }

public enum MessageFlags {
    /// Set once an announcement message is published to its followers.
    public static let crossposted: UInt64 = 1 << 0
    public static let suppressEmbeds: UInt64 = 1 << 2
    public static let voiceMessage: UInt64 = 1 << 13
    public static let componentsV2: UInt64 = 1 << 15
}

public struct Message: Identifiable, Hashable, Sendable {
    func isEditable(by user: Snowflake?) -> Bool {
        author.id == user && delivery == .sent && (kind == 0 || kind == 19) && !usesComponentsV2 && (flags & MessageFlags.voiceMessage) == 0
    }

    public var poll: Poll? = nil
    public let id: Snowflake
    public var channelID: Snowflake
    public var author: User
    public var interactionApplicationID: Snowflake?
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
    /// Discord message type (0 default, 7 join, 19 reply, …).
    public var kind: Int
    public var flags: UInt64
    /// Templated text for system messages; when set the row renders as a system line.
    public var systemText: String?
    public var systemRecipient: MentionRef?
    /// The content is only the URL of its image/gifv embed.
    public var hideContent: Bool
    public var embeds: [Embed]
    public var stickers: [Sticker]
    public var forward: ForwardedMessage?
    public var mentionRefs: [MentionRef]
    public var customEmoji: [CustomEmoji]
    public var components: [MessageComponent]
    /// Server pin state when known.
    public var pinned: Bool = false
    /// The body is meant to be spoken. Discord's `/tts` command sets it.
    public var tts: Bool = false
    /// Guild of the source message, when known.
    public var guildID: Snowflake? = nil

    public init(id: Snowflake, channelID: Snowflake, author: User, content: String, timestamp: Date, editedAt: Date? = nil, reply: ReplyPreview? = nil, reactions: [Reaction] = [], attachments: [Attachment] = [], mentions: [User] = [], mentionsMe: Bool = false, nonce: String? = nil, delivery: DeliveryState = .sent,
                kind: Int = 0, flags: UInt64 = 0, systemText: String? = nil, hideContent: Bool = false, embeds: [Embed] = [], stickers: [Sticker] = [], forward: ForwardedMessage? = nil,
                mentionRefs: [MentionRef] = [], customEmoji: [CustomEmoji] = [], components: [MessageComponent] = [], pinned: Bool = false, guildID: Snowflake? = nil, tts: Bool = false) {
        self.id = id; self.channelID = channelID; self.author = author; self.content = content; self.timestamp = timestamp
        self.interactionApplicationID = author.id
        self.editedAt = editedAt; self.reply = reply; self.reactions = reactions; self.attachments = attachments
        self.mentions = mentions; self.mentionsMe = mentionsMe; self.nonce = nonce; self.delivery = delivery
        self.kind = kind; self.flags = flags; self.systemText = systemText; self.hideContent = hideContent; self.embeds = embeds
        self.stickers = stickers; self.forward = forward; self.mentionRefs = mentionRefs; self.customEmoji = customEmoji; self.components = components
        self.pinned = pinned; self.guildID = guildID; self.tts = tts
    }
    public var pendingUploadNames: [String] = []
    var uploadProgress: PendingUploadProgress?
    public var usesComponentsV2: Bool { flags & MessageFlags.componentsV2 != 0 }
    /// Discord sets the CROSSPOSTED flag once an announcement message is published.
    public var isCrossposted: Bool { flags & MessageFlags.crossposted != 0 }
}

public struct MessageUpload: Hashable, Sendable {
    public var filename: String
    public var data: Data
    public var durationSecs: Double?
    public var waveform: String?
    public var isVoiceMessage: Bool { durationSecs != nil || waveform != nil }
    public init(filename: String, data: Data, durationSecs: Double? = nil, waveform: String? = nil) {
        self.filename = filename
        self.data = data
        self.durationSecs = durationSecs
        self.waveform = waveform
    }
}

/// Which upload path a draft needs. The one-shot multipart request caps one file at 8 MB and
/// the whole body at 10 MB; anything larger goes through the staged upload, where Discord hands
/// out a storage address that accepts a bigger body.
public enum MessageUploadPath: Equatable, Sendable {
    case multipart
    case staged
}

public struct MessageDraft: Hashable, Sendable {
    /// The one-shot multipart ceiling for a single file.
    public static let multipartFileLimit = 8 * 1024 * 1024
    /// The one-shot multipart ceiling for the whole request body.
    public static let multipartTotalLimit = 10 * 1024 * 1024
    /// The largest single file the staged path accepts. The shared upload budget is the real
    /// memory guard; this only rejects a file no budget could ever hold.
    public static let stagedFileLimit = 32 * 1024 * 1024

    public var content: String
    public var nonce: String
    public var replyTo: Snowflake?
    public var files: [MessageUpload]
    /// Whether the message skips the push notification. Discord's `@silent` prefix sets it.
    public var silent: Bool
    /// Whether receiving clients speak the body. Discord's `/tts` prefix sets it.
    public var tts: Bool
    public init(content: String, nonce: String, replyTo: Snowflake? = nil, files: [MessageUpload] = [], silent: Bool = false, tts: Bool = false) {
        self.content = content; self.nonce = nonce; self.replyTo = replyTo; self.files = files
        self.silent = silent; self.tts = tts
    }

    /// Splits Discord's `@silent` prefix off a composer body. The prefix only counts at the
    /// very start and only as a whole word, so `@silentfoo` stays text.
    public static func splitSilentPrefix(_ text: String) -> (content: String, silent: Bool) {
        let prefix = "@silent"
        guard text.hasPrefix(prefix) else { return (text, false) }
        let rest = text.dropFirst(prefix.count)
        guard rest.isEmpty || rest.first == " " || rest.first == "\n" else { return (text, false) }
        return (String(rest).trimmingCharacters(in: .whitespacesAndNewlines), true)
    }

    /// Splits Discord's `/tts` prefix off a composer body. Like `@silent`, the prefix only
    /// counts at the very start and only as a whole word, so `/ttsfoo` stays text.
    public static func splitTTSPrefix(_ text: String) -> (content: String, tts: Bool) {
        let prefix = "/tts"
        guard text.hasPrefix(prefix) else { return (text, false) }
        let rest = text.dropFirst(prefix.count)
        guard rest.isEmpty || rest.first == " " || rest.first == "\n" else { return (text, false) }
        return (String(rest).trimmingCharacters(in: .whitespacesAndNewlines), true)
    }

    /// The path this draft has to take. A draft with no files needs neither.
    public var uploadPath: MessageUploadPath {
        if files.contains(where: \.isVoiceMessage) {
            return .staged
        }
        let total = files.reduce(0) { $0 + $1.data.count }
        if files.contains(where: { $0.data.count > Self.multipartFileLimit })
            || total > Self.multipartTotalLimit {
            return .staged
        }
        return .multipart
    }
}

/// One channel permission overwrite: a role or a member, with the bits it grants and denies.
public struct PermissionOverwrite: Identifiable, Hashable, Sendable {
    public var id: Snowflake { target }
    public var target: Snowflake
    public var isRole: Bool
    public var allow: UInt64
    public var deny: UInt64
    public init(target: Snowflake, isRole: Bool, allow: UInt64, deny: UInt64) {
        self.target = target; self.isRole = isRole; self.allow = allow; self.deny = deny
    }

    /// Inherit leaves the bit out of both fields, so the roles decide.
    public func state(of flag: PermissionFlag) -> PermissionState {
        if allow & flag.bit != 0 { return .allow }
        if deny & flag.bit != 0 { return .deny }
        return .inherit
    }

    public mutating func setState(_ state: PermissionState, for flag: PermissionFlag) {
        allow &= ~flag.bit
        deny &= ~flag.bit
        switch state {
        case .inherit: break
        case .allow: allow |= flag.bit
        case .deny: deny |= flag.bit
        }
    }
}

/// How one permission is set on an overwrite.
public enum PermissionState: Hashable, Sendable, CaseIterable {
    case inherit, allow, deny
}

/// One permission the role and channel editors offer. `bit` is the Discord
/// permission bit, so it can be tested against an overwrite's allow/deny pair.
public struct PermissionFlag: Identifiable, Hashable, Sendable {
    public var id: UInt64 { bit }
    public let bit: UInt64
    /// The catalog namespace for this permission's title and explanation. Resolved on
    /// every read so the text follows the app's locale rather than the launch locale.
    private let key: String
    public init(bit: UInt64, key: String) {
        self.bit = bit; self.key = key
    }

    public var name: String { LocalizedString.string("permissions.\(key).name") }
    public var explanation: String { LocalizedString.string("permissions.\(key).explanation") }

    public static let viewChannel = PermissionFlag(bit: 1 << 10, key: "viewChannel")
    public static let sendMessages = PermissionFlag(bit: 1 << 11, key: "sendMessages")
    /// What a thread asks for instead. Not in `all`: the editor does not offer it yet.
    public static let sendMessagesInThreads = PermissionFlag(bit: 1 << 38, key: "sendMessagesInThreads")
    public static let readMessageHistory = PermissionFlag(bit: 1 << 16, key: "readMessageHistory")
    public static let attachFiles = PermissionFlag(bit: 1 << 15, key: "attachFiles")
    public static let addReactions = PermissionFlag(bit: 1 << 6, key: "addReactions")
    public static let embedLinks = PermissionFlag(bit: 1 << 14, key: "embedLinks")
    public static let manageMessages = PermissionFlag(bit: 1 << 13, key: "manageMessages")
    public static let manageChannels = PermissionFlag(bit: 1 << 4, key: "manageChannels")
    public static let manageRoles = PermissionFlag(bit: 1 << 28, key: "manageRoles")
    public static let createInvite = PermissionFlag(bit: 1 << 0, key: "createInvite")
    /// Server settings. Not in `all`: a channel overwrite cannot grant it.
    public static let manageGuild = PermissionFlag(bit: 1 << 5, key: "manageGuild")
    public static let connect = PermissionFlag(bit: 1 << 20, key: "connect")
    public static let speak = PermissionFlag(bit: 1 << 21, key: "speak")
    public static let muteMembers = PermissionFlag(bit: 1 << 22, key: "muteMembers")
    public static let deafenMembers = PermissionFlag(bit: 1 << 23, key: "deafenMembers")
    public static let moveMembers = PermissionFlag(bit: 1 << 24, key: "moveMembers")
    public static let kickMembers = PermissionFlag(bit: 1 << 1, key: "kickMembers")
    public static let banMembers = PermissionFlag(bit: 1 << 2, key: "banMembers")
    public static let manageNicknames = PermissionFlag(bit: 1 << 27, key: "manageNicknames")
    /// Changing one's own nickname. Not in `all`: only the server profile editor reads it.
    public static let changeNickname = PermissionFlag(bit: 1 << 26, key: "changeNickname")
    public static let moderateMembers = PermissionFlag(bit: 1 << 40, key: "moderateMembers")
    // Server-level permissions the admin menus are gated on. None is in `all`: a channel
    // overwrite cannot grant them, so the editor never offers them.
    public static let manageThreads = PermissionFlag(bit: 1 << 34, key: "manageThreads")
    public static let viewAuditLog = PermissionFlag(bit: 1 << 7, key: "viewAuditLog")
    public static let manageWebhooks = PermissionFlag(bit: 1 << 29, key: "manageWebhooks")
    public static let manageGuildExpressions = PermissionFlag(bit: 1 << 30, key: "manageGuildExpressions")
    public static let createGuildExpressions = PermissionFlag(bit: 1 << 43, key: "createGuildExpressions")
    /// Grants every permission at once. It is not in `all`: Discord ignores it in a
    /// channel overwrite, so the editor never offers it.
    public static let administrator = PermissionFlag(bit: 1 << 3, key: "administrator")

    /// Every permission the server role editor offers, in display order. The channel editor
    /// shows only what a channel can grant; see `ChannelPermissionGroup`.
    public static let all: [PermissionFlag] = [
        .viewChannel, .sendMessages, .readMessageHistory, .attachFiles, .addReactions, .embedLinks,
        .manageMessages, .manageChannels, .manageRoles, .createInvite,
        .connect, .speak, .muteMembers, .deafenMembers, .moveMembers,
        .kickMembers, .banMembers, .manageNicknames, .moderateMembers,
    ]
}
