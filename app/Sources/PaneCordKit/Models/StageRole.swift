import Foundation

/// One member's place on a stage, read from the two voice-state flags Discord reports:
/// `suppress` says whether they may speak, and a request timestamp says whether they
/// raised a hand (or were invited). The four combinations are, per Discord's voice
/// documentation and the desktop client's stage screens:
///
/// - speaker: not suppressed, no request timestamp;
/// - invited to speak: not suppressed, request timestamp set — a moderator's unsuppress
///   sets the timestamp, and the member becomes a speaker by clearing it (accepting);
/// - raised hand: suppressed, request timestamp set;
/// - audience: suppressed, no request timestamp.
public enum StageRole: Hashable, Sendable, CaseIterable {
    case speaker
    case invited
    /// In the audience with a raised hand.
    case raisedHand
    case audience

    public init(suppressed: Bool, requestedToSpeak: Bool) {
        switch (suppressed, requestedToSpeak) {
        case (false, false): self = .speaker
        case (false, true): self = .invited
        case (true, true): self = .raisedHand
        case (true, false): self = .audience
        }
    }

    /// Whether this member may publish audio.
    public var canSpeak: Bool { self == .speaker }
    /// Whether a moderator still owes this member a decision.
    public var isAwaitingDecision: Bool { self == .raisedHand }
}

public extension VoiceParticipant {
    /// This participant's stage role from their current flags.
    var stageRole: StageRole {
        StageRole(suppressed: suppressed, requestedToSpeak: requestedToSpeak)
    }
}

/// The participants of one stage channel grouped by role, each list in roster order.
/// The stage panel draws speakers apart from the audience, the invitations apart from
/// both, and raised hands inside the audience where the member badge sits.
public struct StageGroups: Sendable, Equatable {
    public var speakers: [VoiceParticipant] = []
    public var invited: [VoiceParticipant] = []
    public var raisedHands: [VoiceParticipant] = []
    public var audience: [VoiceParticipant] = []

    public init(_ participants: [VoiceParticipant]) {
        for participant in participants {
            switch participant.stageRole {
            case .speaker: speakers.append(participant)
            case .invited: invited.append(participant)
            case .raisedHand: raisedHands.append(participant)
            case .audience: audience.append(participant)
            }
        }
    }

    /// Everyone in the audience sections, raised hands first as the desktop client
    /// surfaces the people waiting on a decision.
    public var audienceAll: [VoiceParticipant] { raisedHands + audience }

    public func role(of user: Snowflake) -> StageRole? {
        (speakers + invited + raisedHands + audience).first { $0.user == user }?.stageRole
    }
}
