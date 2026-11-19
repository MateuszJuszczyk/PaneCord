import Foundation

/// One application the client can launch as an embedded activity.
public struct DetectableApplication: Identifiable, Hashable, Sendable {
    public var id: Snowflake
    public var name: String
    /// The icon hash, not a URL. Nil when the application has no icon.
    public var icon: String?
    public var description: String
    public var summary: String
    /// Whether the application is a public bot. Activities are not bots, so this is
    /// informational only.
    public var isBotPublic: Bool

    public init(id: Snowflake, name: String, icon: String? = nil, description: String = "",
                summary: String = "", isBotPublic: Bool = false) {
        self.id = id
        self.name = name
        self.icon = icon
        self.description = description
        self.summary = summary
        self.isBotPublic = isBotPublic
    }

    /// The CDN URL for the icon, or nil when the application has none.
    public var iconURL: URL? {
        guard let icon, !icon.isEmpty else { return nil }
        return URL(string: "https://cdn.discordapp.com/app-icons/\(id)/\(icon).png?size=128")
    }

    /// The line a row shows under the name. `summary` is the short form Discord
    /// ships for the directory, so it wins when both are present.
    public var subtitle: String {
        if !summary.isEmpty { return summary }
        return description
    }
}

/// The invite that launches an embedded activity in a channel.
public struct ActivityInvite: Hashable, Sendable {
    public var code: String
    /// The application the invite targets, as the server echoed it back.
    public var applicationID: Snowflake?

    public init(code: String, applicationID: Snowflake? = nil) {
        self.code = code
        self.applicationID = applicationID
    }

    /// The URL a member follows to join the activity.
    public var url: URL? {
        guard !code.isEmpty else { return nil }
        return URL(string: "https://discord.gg/\(code)")
    }
}

/// The bounds Discord accepts for an activity invite. The form clamps to these
/// so a rejected request never leaves the client.
public enum ActivityInviteLimits {
    public static let maximumAge = 604_800
    public static let maximumUses = 100
    public static let defaultAge = 3_600
    public static let defaultUses = 0

    /// Nil when the pair is inside the accepted range.
    public static func rejection(maxAge: Int, maxUses: Int) -> String? {
        if maxAge < 0 || maxAge > maximumAge {
            return LocalizedString.string("activities.invite.ageOutOfRange")
        }
        if maxUses < 0 || maxUses > maximumUses {
            return LocalizedString.string("activities.invite.usesOutOfRange")
        }
        return nil
    }
}
