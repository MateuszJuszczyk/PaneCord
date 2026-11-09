import Foundation

/// A row in the message list: either a day separator or a message.
public enum TimelineItem: Hashable, Sendable, Identifiable {
    case day(Date)
    case message(Message, groupStart: Bool)

    public enum ID: Hashable, Sendable {
        case day(Date)
        case message(Snowflake)
    }

    public var id: ID {
        switch self {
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
    public static func build(_ messages: [Message], calendar: Calendar = .current) -> [TimelineItem] {
        var items: [TimelineItem] = []
        items.reserveCapacity(messages.count + 8)
        var previous: Message?
        for message in messages {
            if previous == nil || !calendar.isDate(previous!.timestamp, inSameDayAs: message.timestamp) {
                items.append(.day(calendar.startOfDay(for: message.timestamp)))
            }
            items.append(.message(message, groupStart: !continues(previous, message, calendar: calendar)))
            previous = message
        }
        return items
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
