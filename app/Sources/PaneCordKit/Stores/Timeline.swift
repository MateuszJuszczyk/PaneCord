import Foundation

/// A row in the message list: either a day separator or a message.
/// What stands above the first message of a conversation once its history is loaded to the end.
public struct ChannelStart: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case channel(symbol: String), thread, direct(User), group
    }
    public var channel: Snowflake
    public var kind: Kind
    public var name: String
    public var topic: String?
}

public enum TimelineItem: Hashable, Sendable, Identifiable {
    case start(ChannelStart)
    case day(Date)
    case message(Message, groupStart: Bool)

    public enum ID: Hashable, Sendable {
        case start(Snowflake)
        case day(Date)
        case message(Snowflake)
    }

    public var id: ID {
        switch self {
        case .start(let start): .start(start.channel)
        case .day(let date): .day(date)
        case .message(let message, _): .message(message.id)
        }
    }

    public var message: Message? {
        if case .message(let m, _) = self { m } else { nil }
    }
}

public enum Timeline {
    /// Messages from the same author within this window are visually grouped.
    public static let groupingWindow: TimeInterval = 7 * 60

    /// True when `current` should render without avatar/name under `previous`.
    public static func continues(_ previous: Message?, _ current: Message, calendar: Calendar = .current) -> Bool {
        guard let previous else { return false }
        guard current.reply == nil else { return false }
        guard previous.author.id == current.author.id else { return false }
        let gap = current.timestamp.timeIntervalSince(previous.timestamp)
        guard gap >= 0, gap <= groupingWindow else { return false }
        return calendar.isDate(previous.timestamp, inSameDayAs: current.timestamp)
    }

    /// Builds rows with day separators and grouping flags. `messages` must be ascending.
    /// Runs on every timeline commit, so the calendar is asked once per day rather than
    /// twice per message: a message inside the current day's interval shares its day.
    public static func build(_ messages: [Message], calendar: Calendar = .current) -> [TimelineItem] {
        var items: [TimelineItem] = []
        items.reserveCapacity(messages.count + 8)
        var previous: Message?
        var day: (start: Date, end: Date)?
        for message in messages {
            let time = message.timestamp
            var sameDay = false
            if let current = day, time >= current.start, time < current.end {
                sameDay = previous != nil
            } else {
                let interval = calendar.dateInterval(of: .day, for: time)
                let start = interval?.start ?? calendar.startOfDay(for: time)
                day = (start, interval?.end ?? start.addingTimeInterval(86_400))
                items.append(.day(start))
            }
            items.append(.message(message, groupStart: !(sameDay && groups(previous, message))))
            previous = message
        }
        return items
    }

    /// Appends `message` to `items` built by `build`, exactly as `build` would have placed it
    /// after `previous` (the last message already in `items`). For live tail appends, so a
    /// new message costs O(1) rather than a rebuild of the whole timeline.
    static func append(_ message: Message, after previous: Message?, to items: inout [TimelineItem],
                       calendar: Calendar = .current) {
        var sameDay = false
        if let previous, let interval = calendar.dateInterval(of: .day, for: previous.timestamp),
           message.timestamp >= interval.start, message.timestamp < interval.end {
            sameDay = true
        } else {
            let interval = calendar.dateInterval(of: .day, for: message.timestamp)
            items.append(.day(interval?.start ?? calendar.startOfDay(for: message.timestamp)))
        }
        items.append(.message(message, groupStart: !(sameDay && groups(previous, message))))
    }

    /// `continues` without the calendar check, for callers that already know both
    /// messages fall on the same day.
    private static func groups(_ previous: Message?, _ current: Message) -> Bool {
        guard let previous, current.reply == nil, previous.author.id == current.author.id else { return false }
        let gap = current.timestamp.timeIntervalSince(previous.timestamp)
        return gap >= 0 && gap <= groupingWindow
    }
}

/// Where the viewport is pinned while the list changes underneath it.
public struct ScrollAnchor: Equatable, Sendable {
    public var itemID: TimelineItem.ID
    /// Distance from the top of the visible area to the top of the anchor row.
    public var offset: Double
    public init(itemID: TimelineItem.ID, offset: Double) { self.itemID = itemID; self.offset = offset }

    /// The new scroll origin that keeps the anchor row exactly where it was, given the
    /// anchor row's new top in document coordinates. Nil when the anchor vanished.
    public func restoredOrigin(items: [TimelineItem], rowTop: (Int) -> Double) -> Double? {
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return nil }
        return rowTop(index) - offset
    }
}

public enum TimelineChange: Equatable, Sendable {
    case reload
    case prepend(count: Int)
    case append(fromMe: Bool)
    case update
}
