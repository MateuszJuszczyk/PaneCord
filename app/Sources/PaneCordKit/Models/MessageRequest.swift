import Foundation

/// Discord's relationship kinds, as the wire reports them.
public enum RelationshipKind: UInt64, Sendable {
    case none = 0
    case friend = 1
    case blocked = 2
    case incomingRequest = 3
    case outgoingRequest = 4
}

/// Discord marks an actual request on the DM independently of friendship.
public enum MessageRequest {
    public static func isRequest(_ channel: PrivateChannel, relationship: RelationshipEntry?) -> Bool {
        channel.isMessageRequest && !channel.isGroup && channel.recipients.count == 1
            && relationship?.kind != RelationshipKind.blocked.rawValue
    }
}
