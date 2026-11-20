import Foundation

/// Whether an age-restricted channel may be read.
///
/// Discord stores the account's choice in `viewNsfwGuilds`. With it off, opening an
/// age-restricted channel shows an interstitial instead of the timeline, and the
/// acknowledgement lasts for the session rather than being written back to the account.
public struct AgeRestriction: Equatable, Sendable {
    /// The account allows age-restricted content without asking.
    public var allowsNSFW: Bool
    /// Channels the reader has already opened past the interstitial this session.
    public var acknowledged: Set<Snowflake>

    public init(allowsNSFW: Bool = false, acknowledged: Set<Snowflake> = []) {
        self.allowsNSFW = allowsNSFW
        self.acknowledged = acknowledged
    }

    /// Reads the account settings. An unreported flag asks, which is the safe default.
    public init(_ settings: UserSettings?, acknowledged: Set<Snowflake> = []) {
        self.init(allowsNSFW: settings?.viewNsfwGuilds ?? false, acknowledged: acknowledged)
    }

    /// True when the channel is age-restricted and the reader has not yet agreed to see it.
    public func needsConfirmation(_ channel: Channel) -> Bool {
        channel.isNSFW && !allowsNSFW && !acknowledged.contains(channel.id)
    }

    /// Records one acknowledgement. Returns the same value when the channel was already
    /// acknowledged, so a repeated tap does not churn the view.
    public func acknowledging(_ channelID: Snowflake) -> AgeRestriction {
        guard !acknowledged.contains(channelID) else { return self }
        var next = self
        next.acknowledged.insert(channelID)
        return next
    }
}
