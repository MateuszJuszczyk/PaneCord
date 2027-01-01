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
    /// Present only on a recurring event. Nil means the event happens once.
    public var recurrenceRule: RecurrenceRule?
    /// The occurrences that were cancelled or moved. Empty for a one-off event.
    public var exceptions: [ScheduledEventException]

    public init(id: Snowflake, name: String, description: String? = nil, start: Date?, end: Date? = nil,
                status: Status, entityType: EntityType, channelID: Snowflake? = nil, location: String? = nil,
                interestedCount: Int = 0, rawStart: String? = nil, imageHash: String? = nil,
                guildID: Snowflake? = nil, recurrenceRule: RecurrenceRule? = nil,
                exceptions: [ScheduledEventException] = []) {
        self.id = id; self.name = name; self.description = description
        self.start = start; self.end = end
        self.status = status; self.entityType = entityType
        self.channelID = channelID; self.location = location
        self.interestedCount = interestedCount; self.rawStart = rawStart
        self.imageHash = imageHash; self.guildID = guildID
        self.recurrenceRule = recurrenceRule; self.exceptions = exceptions
    }

    /// True when the event repeats.
    public var isRecurring: Bool { recurrenceRule != nil }

    /// The occurrences that are cancelled, in the order Discord listed them.
    public var cancelledOccurrences: [ScheduledEventException] {
        exceptions.filter(\.isCanceled)
    }

    /// The occurrences that were moved to a new time.
    public var movedOccurrences: [ScheduledEventException] {
        exceptions.filter { !$0.isCanceled }
    }

    /// The cover image's CDN URL, or nil when the event has none. Discord serves event covers
    /// from the guild-events path, not the generic attachment one.
    public var imageURL: URL? {
        guard let imageHash, !imageHash.isEmpty, guildID != nil else { return nil }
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

/// How often a recurring scheduled event repeats. Discord sends this only on the event
/// object; the create and modify routes accept it as `recurrence_rule`.
public struct RecurrenceRule: Hashable, Sendable {
    /// How often the event repeats.
    public enum Frequency: UInt8, Sendable {
        case yearly = 0
        case monthly = 1
        case weekly = 2
        case daily = 3
        /// A frequency this build does not know, so an unknown rule still lists.
        case unknown = 255

        public var unit: String {
            switch self {
            case .yearly: LocalizedString.string("members.events.recurrence.unitYearly")
            case .monthly: LocalizedString.string("members.events.recurrence.unitMonthly")
            case .weekly: LocalizedString.string("members.events.recurrence.unitWeekly")
            case .daily: LocalizedString.string("members.events.recurrence.unitDaily")
            case .unknown: LocalizedString.string("members.events.recurrence.unitUnknown")
            }
        }
    }

    /// One nth weekday of the month, such as the second Tuesday.
    public struct NWeekday: Hashable, Sendable {
        /// 1 through 5, or -1 for the last one in the month.
        public var n: Int
        /// 0 Monday through 6 Sunday.
        public var day: Int

        public init(n: Int, day: Int) {
            self.n = n; self.day = day
        }
    }

    /// The first occurrence, exactly as the core reported it.
    public var start: String
    /// The last possible occurrence, or nil when the rule repeats forever.
    public var end: String?
    public var frequency: Frequency
    /// Every how many `frequency` units.
    public var interval: Int
    /// 0 Monday through 6 Sunday.
    public var byWeekday: [Int]
    public var byNWeekday: [NWeekday]
    /// 1 through 12.
    public var byMonth: [Int]
    /// 1 through 31, or -1 for the last day of the month.
    public var byMonthDay: [Int]
    /// 1 through 364, or -1 for the last day of the year.
    public var byYearDay: [Int]
    /// How many occurrences the event holds in total.
    public var count: Int?

    public init(start: String, end: String? = nil, frequency: Frequency, interval: Int = 1,
                byWeekday: [Int] = [], byNWeekday: [NWeekday] = [], byMonth: [Int] = [],
                byMonthDay: [Int] = [], byYearDay: [Int] = [], count: Int? = nil) {
        self.start = start; self.end = end
        self.frequency = frequency; self.interval = interval
        self.byWeekday = byWeekday; self.byNWeekday = byNWeekday
        self.byMonth = byMonth; self.byMonthDay = byMonthDay
        self.byYearDay = byYearDay; self.count = count
    }

    /// A short human summary, such as "Every 2 weeks on Monday and Wednesday". The weekday
    /// names come from the system rather than from the catalog, in the interface language.
    public var summary: String {
        let every = interval <= 1
            ? LocalizedString.string("members.events.recurrence.every", frequency.unit)
            : LocalizedString.string("members.events.recurrence.everyN", interval, frequency.unit)
        var parts = [every]
        if !byWeekday.isEmpty {
            let names = byWeekday.sorted().map(Self.weekdayName)
            parts.append(LocalizedString.string("members.events.recurrence.onDays",
                                                Self.list(names)))
        }
        if !byNWeekday.isEmpty {
            let names = byNWeekday.map { "\(Self.ordinal($0.n)) \(Self.weekdayName($0.day))" }
            parts.append(LocalizedString.string("members.events.recurrence.onDays",
                                                Self.list(names)))
        }
        if let count {
            parts.append(LocalizedString.string("members.events.recurrence.times", count))
        }
        return parts.joined(separator: " ")
    }

    /// The localized name of a weekday, where 0 is Monday. An out-of-range day falls back to
    /// its number rather than crashing.
    public static func weekdayName(_ day: Int) -> String {
        var calendar = Calendar.current
        calendar.locale = LocalizedString.locale
        let names = calendar.weekdaySymbols
        // `weekdaySymbols` starts at Sunday, while Discord starts at Monday.
        guard (0...6).contains(day) else { return "\(day)" }
        return names[(day + 1) % 7]
    }

    /// "1st", "2nd", "3rd", "4th", "5th", or "last" for -1. The ordinal comes from the
    /// system formatter, because every language spells it differently.
    public static func ordinal(_ n: Int) -> String {
        if n == -1 { return LocalizedString.string("members.events.recurrence.last") }
        let formatter = NumberFormatter()
        formatter.locale = LocalizedString.locale
        formatter.numberStyle = .ordinal
        return formatter.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    /// Joins names the way the locale does, so a two-item list reads "A and B".
    static func list(_ items: [String]) -> String {
        items.formatted(.list(type: .and).locale(LocalizedString.locale))
    }
}

/// One occurrence of a recurring event that was cancelled or moved.
public struct ScheduledEventException: Identifiable, Hashable, Sendable {
    public var id: Snowflake { eventID }
    public var eventID: Snowflake
    /// The new start of a moved occurrence. Nil means the occurrence is cancelled.
    public var start: Date?
    public var end: Date?
    /// The start exactly as the core reported it, shown when `start` is nil.
    public var rawStart: String?
    /// True when the occurrence is cancelled rather than moved.
    public var isCanceled: Bool

    public init(eventID: Snowflake, start: Date? = nil, end: Date? = nil,
                rawStart: String? = nil, isCanceled: Bool) {
        self.eventID = eventID; self.start = start; self.end = end
        self.rawStart = rawStart; self.isCanceled = isCanceled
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
    /// Makes the event repeat. Nil leaves the rule alone on modify, and creates a one-off
    /// event on create.
    public var recurrenceRule: RecurrenceRule?

    public init(name: String? = nil, description: String? = nil, start: Date? = nil, end: Date? = nil,
                status: ScheduledEvent.Status? = nil, entityType: ScheduledEvent.EntityType? = nil,
                channelID: Snowflake? = nil, location: String? = nil,
                image: String? = nil, clearImage: Bool = false,
                recurrenceRule: RecurrenceRule? = nil) {
        self.name = name; self.description = description
        self.start = start; self.end = end
        self.status = status; self.entityType = entityType
        self.channelID = channelID; self.location = location
        self.image = image; self.clearImage = clearImage
        self.recurrenceRule = recurrenceRule
    }

    /// True when the draft carries nothing to send.
    public var isEmpty: Bool {
        name == nil && description == nil && start == nil && end == nil
            && status == nil && entityType == nil && channelID == nil && location == nil
            && image == nil && !clearImage && recurrenceRule == nil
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
