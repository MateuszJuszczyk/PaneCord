import Foundation

/// Discord's relationship kinds, as the wire reports them.
public enum RelationshipKind: UInt64, Sendable {
    case none = 0
    case friend = 1
    case blocked = 2
    case incomingRequest = 3
    case outgoingRequest = 4
}

/// A one-to-one DM from someone the account has no relationship with is a message
/// request until the user accepts or blocks it.
public enum MessageRequest {
    /// True when `channel` is a one-to-one DM whose recipient has no relationship, a
    /// `none` relationship or an incoming request. A group DM, a channel with more than
    /// one recipient and a DM with a friend, a blocked user or an outgoing request are
    /// ordinary conversations. A relationship of an unknown kind is not a request, so a
    /// projection gap never hides a conversation.
    public static func isRequest(_ channel: PrivateChannel, relationship: RelationshipEntry?) -> Bool {
        guard channel.recipients.count == 1 else { return false }
        guard let relationship else { return true }
        guard let kind = relationship.kind.flatMap(RelationshipKind.init(rawValue:)) else { return false }
        return kind == .none || kind == .incomingRequest
    }
}
