import Foundation

/// A guild member prune: remove members who have not been seen for a number of days.
/// Discord accepts 1 to 30 days and can restrict the prune to members holding none of
/// the listed roles.
public struct GuildPrune: Hashable, Sendable {
    public static let minimumDays = 1
    public static let maximumDays = 30

    public var guildID: Snowflake
    public var days: Int
    /// Members holding any of these roles are kept.
    public var roles: [Snowflake]

    public init(guildID: Snowflake, days: Int = 7, roles: [Snowflake] = []) {
        self.guildID = guildID; self.days = days; self.roles = roles
    }

    public var isValid: Bool {
        (Self.minimumDays...Self.maximumDays).contains(days)
    }

    /// The confirmation line, so the sheet states the consequence before the call.
    public func confirmation(count: Int?) -> String {
        guard let count else {
            return LocalizedString.string("members.prune.confirmUnknown", days)
        }
        return LocalizedString.string("members.prune.confirm", count, days)
    }
}
