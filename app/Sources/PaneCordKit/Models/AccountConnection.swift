import Foundation

/// One connected account on the signed-in user's profile. `kind` is Discord's connection
/// type — `github`, `steam`, `twitch` and so on — and `id` is the account id on that
/// service, not a snowflake, so both stay strings.
public struct AccountConnection: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var kind: String
    public var revoked: Bool?
    public var verified: Bool?
    public var friendSync: Bool?
    public var showActivity: Bool?
    public var twoWayLink: Bool?
    /// 0 is shown to everyone, 1 is hidden.
    public var visibility: UInt64?

    public init(id: String, name: String, kind: String, revoked: Bool? = nil, verified: Bool? = nil,
                friendSync: Bool? = nil, showActivity: Bool? = nil, twoWayLink: Bool? = nil,
                visibility: UInt64? = nil) {
        self.id = id; self.name = name; self.kind = kind
        self.revoked = revoked; self.verified = verified
        self.friendSync = friendSync; self.showActivity = showActivity
        self.twoWayLink = twoWayLink; self.visibility = visibility
    }

    /// The providers the official desktop client offers through its browser authorization
    /// flow, in the order its list shows them. `domain` has no OAuth flow (Discord checks
    /// a DNS TXT record instead), so it is not offered here.
    public static let addableKinds: [String] = [
        "spotify", "twitch", "youtube", "github", "steam", "epicgames", "xbox",
        "battlenet", "riotgames", "leagueoflegends", "playstation", "facebook", "twitter",
        "bluesky", "reddit", "bungie", "roblox", "soundcloud", "mastodon", "tiktok",
    ]

    /// The service's display name. Discord's own client shows the type capitalised, with
    /// the two multi-word types spelled out.
    public var serviceName: String {
        switch kind {
        case "amazon-music": "Amazon Music"
        case "battlenet": "Battle.net"
        case "bluesky": "Bluesky"
        case "bungie": "Bungie.net"
        case "crunchyroll": "Crunchyroll"
        case "domain": LocalizedString.string("profile.connection.domain")
        case "ebay": "eBay"
        case "epicgames": "Epic Games"
        case "facebook": "Facebook"
        case "github": "GitHub"
        case "instagram": "Instagram"
        case "leagueoflegends": "League of Legends"
        case "mastodon": "Mastodon"
        case "paypal": "PayPal"
        case "playstation", "playstation-stg": "PlayStation"
        case "reddit": "Reddit"
        case "riotgames": "Riot Games"
        case "roblox": "Roblox"
        case "samsung": "Samsung Galaxy"
        case "skype": "Skype"
        case "soundcloud": "SoundCloud"
        case "spotify": "Spotify"
        case "steam": "Steam"
        case "tiktok": "TikTok"
        case "twitch": "Twitch"
        case "twitter": "X"
        case "xbox": "Xbox"
        case "youtube": "YouTube"
        default: kind.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    /// SF Symbol for the service, or a generic link when the type is one this build does
    /// not know.
    public var symbolName: String {
        switch kind {
        case "github": "chevron.left.forwardslash.chevron.right"
        case "steam", "epicgames", "playstation", "xbox", "battlenet", "riotgames",
             "leagueoflegends": "gamecontroller.fill"
        case "twitch", "youtube": "play.rectangle.fill"
        case "reddit": "bubble.left.and.bubble.right.fill"
        case "twitter", "bluesky", "mastodon": "at"
        case "instagram": "camera.fill"
        case "facebook": "person.2.fill"
        case "domain": "globe"
        default: "link"
        }
    }

    /// Whether the account is hidden from the profile. Discord stores 1 for hidden.
    public var isHidden: Bool { visibility == 1 }

    /// A revoked connection is one Discord could not verify any more; it stays listed so
    /// the user can remove it.
    public var isRevoked: Bool { revoked == true }
}
