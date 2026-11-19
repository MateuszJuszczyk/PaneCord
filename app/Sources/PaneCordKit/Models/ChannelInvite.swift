import Foundation

/// One invite as the management routes return it. `maxUses` of zero means unlimited and
/// `maxAge` of zero means the invite never expires.
public struct ChannelInvite: Hashable, Sendable, Identifiable {
    public var code: String
    public var guildID: Snowflake?
    public var channelID: Snowflake
    public var inviter: User?
    public var uses: Int
    public var maxUses: Int
    public var maxAge: Int
    public var temporary: Bool
    public var createdAt: Date?
    public var expiresAt: Date?

    /// The code is unique per invite, so it is the identity.
    public var id: String { code }

    public init(code: String, guildID: Snowflake? = nil, channelID: Snowflake = 0,
                inviter: User? = nil, uses: Int = 0, maxUses: Int = 0, maxAge: Int = 0,
                temporary: Bool = false, createdAt: Date? = nil, expiresAt: Date? = nil) {
        self.code = code; self.guildID = guildID; self.channelID = channelID
        self.inviter = inviter; self.uses = uses; self.maxUses = maxUses
        self.maxAge = maxAge; self.temporary = temporary
        self.createdAt = createdAt; self.expiresAt = expiresAt
    }

    /// The link a member can paste anywhere.
    public var url: URL? { URL(string: "https://discord.gg/\(code)") }

    /// "2 of 10 uses" or "2 uses, unlimited", so the row reads as a sentence.
    public var usesText: String {
        maxUses == 0
            ? LocalizedString.string("members.invites.usesUnlimited", uses)
            : LocalizedString.string("members.invites.uses", uses, maxUses)
    }

    /// "Never expires", "Expires in 7 days" or "Expired", from the reported lifetime.
    public var expiryText: String {
        if let expiresAt, expiresAt <= Date() { return LocalizedString.string("members.invites.expired") }
        guard maxAge > 0 else { return LocalizedString.string("members.invites.neverExpires") }
        let days = maxAge / 86_400
        if days >= 1 {
            return days == 1
                ? LocalizedString.string("members.invites.expiresInOneDay")
                : LocalizedString.string("members.invites.expiresInDays", days)
        }
        let hours = max(1, maxAge / 3_600)
        return hours == 1
            ? LocalizedString.string("members.invites.expiresInOneHour")
            : LocalizedString.string("members.invites.expiresInHours", hours)
    }

    /// Whether the invite can still be used. An invite with no expiry never lapses.
    public var isActive: Bool {
        guard let expiresAt else { return true }
        return expiresAt > Date()
    }
}

/// The lifetime choices the create form offers, in seconds. Zero means never expires.
public enum InviteLifetime: Int, CaseIterable, Identifiable, Sendable {
    case thirtyMinutes = 1_800
    case oneHour = 3_600
    case sixHours = 21_600
    case twelveHours = 43_200
    case oneDay = 86_400
    case sevenDays = 604_800
    case never = 0

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .thirtyMinutes: LocalizedString.string("members.invites.lifetime.30m")
        case .oneHour: LocalizedString.string("members.invites.lifetime.1h")
        case .sixHours: LocalizedString.string("members.invites.lifetime.6h")
        case .twelveHours: LocalizedString.string("members.invites.lifetime.12h")
        case .oneDay: LocalizedString.string("members.invites.lifetime.1d")
        case .sevenDays: LocalizedString.string("members.invites.lifetime.7d")
        case .never: LocalizedString.string("members.invites.lifetime.never")
        }
    }
}

/// The use-count choices the create form offers. Zero means unlimited.
public enum InviteUseLimit: Int, CaseIterable, Identifiable, Sendable {
    case unlimited = 0
    case one = 1
    case five = 5
    case ten = 10
    case twentyFive = 25
    case fifty = 50
    case oneHundred = 100

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .unlimited: LocalizedString.string("members.invites.usesUnlimitedOption")
        case .one: LocalizedString.string("members.invites.usesOption.one")
        default: LocalizedString.string("members.invites.usesOption.other", rawValue)
        }
    }
}
