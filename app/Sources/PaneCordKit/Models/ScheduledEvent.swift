import Foundation

/// One guild scheduled event, projected from the core's event record.
public struct ScheduledEvent: Identifiable, Hashable, Sendable {
    /// Where the event happens.
    public enum EntityType: UInt8, Sendable {
        case stage = 1
        case voice = 2
        case external = 3
        /// A kind this build does not know, so an unknown event still lists.
        case unknown = 0

        public var title: String {
            switch self {
            case .stage: LocalizedString.string("members.events.placeStage")
            case .voice: LocalizedString.string("members.events.placeVoice")
            case .external: LocalizedString.string("members.events.placeExternal")
            case .unknown: LocalizedString.string("members.events.placeUnknown")
            }
        }
    }

    /// How far the event has got.
    public enum Status: UInt8, Sendable {
        case scheduled = 1
        case active = 2
        case completed = 3
        case cancelled = 4
        /// A kind this build does not know, so an unknown event still lists.
        case unknown = 0

        public var title: String {
            switch self {
            case .scheduled: LocalizedString.string("members.events.status.scheduled")
            case .active: LocalizedString.string("members.events.status.active")
            case .completed: LocalizedString.string("members.events.status.completed")
            case .cancelled: LocalizedString.string("members.events.status.cancelled")
            case .unknown: LocalizedString.string("members.events.status.unknown")
            }
        }
    }

    public var id: Snowflake
    public var name: String
    public var description: String?
    /// Nil when the core reported a start time this build cannot parse.
    public var start: Date?
    public var end: Date?
    public var status: Status
    public var entityType: EntityType
    /// The channel a voice or stage event happens in.
    public var channelID: Snowflake?
    /// Where an external event happens.
    public var location: String?
    public var interestedCount: Int
    /// The start timestamp exactly as the core reported it, shown when `start` is nil.
    public var rawStart: String?
    /// The cover image's hash, as Discord reports it. Nil when the event has no cover.
    public var imageHash: String?
    /// The guild the event belongs to, needed to build the cover URL.
    public var guildID: Snowflake?

    public init(id: Snowflake, name: String, description: String? = nil, start: Date?, end: Date? = nil,
                status: Status, entityType: EntityType, channelID: Snowflake? = nil, location: String? = nil,
                interestedCount: Int = 0, rawStart: String? = nil, imageHash: String? = nil,
                guildID: Snowflake? = nil) {
        self.id = id; self.name = name; self.description = description
        self.start = start; self.end = end
        self.status = status; self.entityType = entityType
        self.channelID = channelID; self.location = location
        self.interestedCount = interestedCount; self.rawStart = rawStart
        self.imageHash = imageHash; self.guildID = guildID
    }

    /// The cover image's CDN URL, or nil when the event has none. Discord serves event covers
    /// from the guild-events path, not the generic attachment one.
    public var imageURL: URL? {
        guard let imageHash, !imageHash.isEmpty, let guildID else { return nil }
        return URL(string: "https://cdn.discordapp.com/guild-events/\(id)/\(imageHash).png?size=1024")
    }
}

extension ScheduledEvent {
    /// Discord sends ISO 8601 with fractional seconds and an offset; the core can also hand
    /// back a bare timestamp with neither. Anything else parses as nil instead of crashing.
    public static func parseTimestamp(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: value) { return date }
        // A timestamp with no offset is read as UTC, which is what Discord sends.
        let bare = DateFormatter()
        bare.locale = Locale(identifier: "en_US_POSIX")
        bare.timeZone = TimeZone(secondsFromGMT: 0)
        bare.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return bare.date(from: value)
    }
}

/// The fields a create or modify call sends. A nil field is left unchanged on modify;
/// create requires `name`, `start` and `entityType`.
public struct ScheduledEventDraft: Hashable, Sendable {
    public var name: String?
    public var description: String?
    public var start: Date?
    public var end: Date?
    public var status: ScheduledEvent.Status?
    public var entityType: ScheduledEvent.EntityType?
    public var channelID: Snowflake?
    public var location: String?
    /// A new cover image as a `data:image/…;base64,` URI. Nil leaves the cover alone.
    public var image: String?
    /// Clears the cover. Discord takes an explicit null, so this is a separate flag rather
    /// than an empty string.
    public var clearImage: Bool

    public init(name: String? = nil, description: String? = nil, start: Date? = nil, end: Date? = nil,
                status: ScheduledEvent.Status? = nil, entityType: ScheduledEvent.EntityType? = nil,
                channelID: Snowflake? = nil, location: String? = nil,
                image: String? = nil, clearImage: Bool = false) {
        self.name = name; self.description = description
        self.start = start; self.end = end
        self.status = status; self.entityType = entityType
        self.channelID = channelID; self.location = location
        self.image = image; self.clearImage = clearImage
    }

    /// True when the draft carries nothing to send.
    public var isEmpty: Bool {
        name == nil && description == nil && start == nil && end == nil
            && status == nil && entityType == nil && channelID == nil && location == nil
            && image == nil && !clearImage
    }

    /// The first problem the core would refuse, or nil when the draft is acceptable.
    public var validationFailure: ValidationFailure? {
        if image != nil && clearImage { return .bothImageForms }
        if let image, !ScheduledEventDraft.isImageDataURI(image) { return .imageNotADataURI }
        return nil
    }

    public enum ValidationFailure: Equatable, Sendable {
        case bothImageForms
        case imageNotADataURI

        public var message: String {
            switch self {
            case .bothImageForms: LocalizedString.string("members.events.image.bothForms")
            case .imageNotADataURI: LocalizedString.string("members.events.image.notADataURI")
            }
        }
    }

    /// Whether a string is a base64 image data URI, which is the only form Discord accepts
    /// for a cover image.
    public static func isImageDataURI(_ value: String) -> Bool {
        value.hasPrefix("data:image/") && value.contains(";base64,")
    }
}
