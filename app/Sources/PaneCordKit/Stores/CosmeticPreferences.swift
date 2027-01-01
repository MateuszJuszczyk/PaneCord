import Foundation
import Observation

/// Whether other people's purchased cosmetics are drawn. PaneCord shows them by default; turning
/// one off never touches the account's own, so a person still sees what they equipped.
@MainActor @Observable
public final class CosmeticPreferences {
    public static let shared = CosmeticPreferences()

    public enum Kind: String, CaseIterable, Sendable {
        case decorations, nameplates, nameStyles, effects
    }

    @ObservationIgnored private let defaults: UserDefaults
    private var hidden: Set<Kind>
    /// The signed-in account, whose own cosmetics are always drawn.
    public var ownID: Snowflake?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hidden = Set(Kind.allCases.filter { defaults.bool(forKey: Self.key($0)) })
    }

    public func isShown(_ kind: Kind) -> Bool { !hidden.contains(kind) }

    public func setShown(_ kind: Kind, _ shown: Bool) {
        defaults.set(!shown, forKey: Self.key(kind))
        if shown { hidden.remove(kind) } else { hidden.insert(kind) }
    }

    /// Whether `user`'s cosmetic of this kind is drawn.
    public func allows(_ kind: Kind, for user: Snowflake) -> Bool { user == ownID || isShown(kind) }

    private static func key(_ kind: Kind) -> String { "PaneCord.cosmetics.hide.\(kind.rawValue)" }
}

/// A cosmetic picked on this Mac is drawn even where the preferences hide other people's own.
extension User {
    @MainActor var shownDecoration: AvatarDecoration? { shownDecoration(local: .shared) }
    @MainActor func shownDecoration(local: LocalCosmeticsStore) -> AvatarDecoration? {
        local.avatarDecoration(for: id)
            ?? (CosmeticPreferences.shared.allows(.decorations, for: id) ? avatarDecoration : nil)
    }
    @MainActor var shownNameplate: Nameplate? { shownNameplate(local: .shared) }
    @MainActor func shownNameplate(local: LocalCosmeticsStore) -> Nameplate? {
        local.nameplate(for: id)
            ?? (CosmeticPreferences.shared.allows(.nameplates, for: id) ? nameplate : nil)
    }
    @MainActor var shownNameStyle: NameStyle? {
        CosmeticPreferences.shared.allows(.nameStyles, for: id) ? nameStyle : nil
    }
}
