import Foundation

/// Old-coordinate removals, final-coordinate insertions/reloads. Surviving identities must
/// retain order; replacements (including nonce echoes) are remove + insert, never moves.
struct MessageListPlan: Equatable {
    var removals: IndexSet
    var insertions: IndexSet
    var reloads: IndexSet

    static func make(old: [TimelineItem], new: [TimelineItem]) -> Self? {
        let oldIDs = old.map(\.id), newIDs = new.map(\.id)
        let oldSet = Set(oldIDs), newSet = Set(newIDs)
        guard oldSet.count == old.count, newSet.count == new.count,
              oldIDs.filter(newSet.contains) == newIDs.filter(oldSet.contains) else { return nil }
        let previous = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
        return Self(removals: IndexSet(old.indices.filter { !newSet.contains(old[$0].id) }),
                    insertions: IndexSet(new.indices.filter { !oldSet.contains(new[$0].id) }),
                    // Equality includes groupStart: the successor whose grouping changed reloads.
                    reloads: IndexSet(new.indices.filter { index in previous[new[index].id].map { $0 != new[index] } ?? false }))
    }
}

/// Keyboard navigation for the message list: a key, the current selection and the row count
/// map onto the next selected row and the scroll the list performs for it.
enum MessageListKeyboard {
    enum Key: Equatable, CaseIterable {
        case up, down, pageUp, pageDown, home, end
    }

    /// What the list does with the scroll position once the selection has moved.
    enum Scroll: Equatable {
        /// The selected row is already inside the viewport.
        case none
        /// Scroll the row into view.
        case row(Int)
    }

    struct Move: Equatable {
        var selection: Int?
        var scroll: Scroll
    }

    /// `pageSize` is the number of rows the viewport shows; a page move is one viewport.
    /// A selection outside the list is clamped, and an empty list has no selection at all.
    static func move(_ key: Key, selection: Int?, rowCount: Int, pageSize: Int) -> Move {
        guard rowCount > 0 else { return Move(selection: nil, scroll: .none) }
        let last = rowCount - 1
        let current = selection.map { min(max($0, 0), last) }
        let page = max(1, pageSize)
        let target: Int
        switch key {
        case .up: target = current.map { max(0, $0 - 1) } ?? last
        case .down: target = current.map { min(last, $0 + 1) } ?? 0
        case .pageUp: target = current.map { max(0, $0 - page) } ?? last
        case .pageDown: target = current.map { min(last, $0 + page) } ?? 0
        case .home: target = 0
        case .end: target = last
        }
        return Move(selection: target, scroll: target == selection ? .none : .row(target))
    }
}

extension MessageListPlan {
    /// Row index of the unread divider: the first message newer than the channel's last-read
    /// message. Nil when the channel is read, the marker is unknown, or the marker itself is
    /// outside the loaded window — without it the divider could not be placed truthfully.
    static func unreadDividerIndex(items: [TimelineItem], lastRead: Snowflake?, hasUnread: Bool) -> Int? {
        guard hasUnread, let lastRead,
              items.contains(where: { $0.message?.id == lastRead }) else { return nil }
        return items.firstIndex { item in
            guard let message = item.message else { return false }
            return message.id > lastRead
        }
    }
}
