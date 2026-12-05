import Foundation

/// Global profile details read directly from the signed-in account's profile.
public struct AccountProfileDetails: Sendable {
    public let bio: String
    public let pronouns: String
    public let accentColor: UInt32?
    public let canEditAccentColor: Bool
    public let bannerURL: URL?

    public init(bio: String, pronouns: String, accentColor: UInt32?, canEditAccentColor: Bool, bannerURL: URL?) {
        self.bio = bio
        self.pronouns = pronouns
        self.accentColor = accentColor
        self.canEditAccentColor = canEditAccentColor
        self.bannerURL = bannerURL
    }
}

public struct AccountProfilePatch: Equatable, Sendable {
    public enum AccentChange: Equatable, Sendable {
        case set(UInt32)
        case clear
    }

    public let bio: String?
    public let pronouns: String?
    public let accentColor: AccentChange?
}

struct AccountProfileScope: Hashable, Identifiable {
    let userID: Snowflake
    let generation: UInt64
    var id: Self { self }
}

struct AccountProfileDraft {
    static let bioLimit = 190
    static let pronounsLimit = 40

    var bio: String
    var pronouns: String
    var accentColor: UInt32?

    init(_ profile: AccountProfileDetails) {
        bio = profile.bio
        pronouns = profile.pronouns
        accentColor = profile.accentColor
    }

    func changes(from profile: AccountProfileDetails) -> AccountProfilePatch? {
        let bio = bio == profile.bio ? nil : bio
        let pronouns = pronouns == profile.pronouns ? nil : pronouns
        let color: AccountProfilePatch.AccentChange? = profile.canEditAccentColor && accentColor != profile.accentColor
            ? accentColor.map(AccountProfilePatch.AccentChange.set) ?? .clear : nil
        guard bio != nil || pronouns != nil || color != nil else { return nil }
        return AccountProfilePatch(bio: bio, pronouns: pronouns, accentColor: color)
    }

    static func boundedText(_ value: String, limit: Int, multiline: Bool = false) -> String {
        let scalars = value.unicodeScalars.lazy.filter { scalar in
            scalar.properties.generalCategory != .control || (multiline && "\r\n\t".unicodeScalars.contains(scalar))
        }
        return String(String.UnicodeScalarView(scalars.prefix(limit)))
    }
}
