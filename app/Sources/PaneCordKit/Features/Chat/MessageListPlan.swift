import Foundation

/// Old-coordinate removals, final-coordinate insertions/reloads. Surviving identities must
/// retain order; replacements (including nonce echoes) are remove + insert, never moves.
struct MessageListPlan: Equatable {
    var removals: IndexSet
    var insertions: IndexSet
    var reloads: IndexSet

    static func make(old: [TimelineItem], new: [TimelineItem], assumeUniqueOld: Bool = false) -> Self? {
        if assumeUniqueOld, old.count == new.count {
            var allSamePosition = true
            var reloads = IndexSet()
            for i in old.indices {
                if old[i].id != new[i].id {
                    allSamePosition = false
                    break
                }
                if old[i] != new[i] { reloads.insert(i) }
            }
            if allSamePosition {
                return Self(removals: IndexSet(), insertions: IndexSet(), reloads: reloads)
            }
        }
        if assumeUniqueOld, let tail = appendPlan(old: old, new: new) { return tail }
        var oldIndex = Dictionary<TimelineItem.ID, Int>(minimumCapacity: old.count)
        for (i, item) in old.enumerated() {
            guard oldIndex.updateValue(i, forKey: item.id) == nil else { return nil }
        }
        var seenOld = [Bool](repeating: false, count: old.count)
        var seenInserted: Set<TimelineItem.ID> = []
        var insertions = IndexSet()
        var reloads = IndexSet()
        var lastOld = -1
        for (newIdx, item) in new.enumerated() {
            if let prevIdx = oldIndex[item.id] {
                // Duplicate surviving ID or relative order inversion.
                guard prevIdx > lastOld else { return nil }
                lastOld = prevIdx
                seenOld[prevIdx] = true
                // Equality includes groupStart: the successor whose grouping changed reloads.
                if old[prevIdx] != item { reloads.insert(newIdx) }
            } else {
                guard seenInserted.insert(item.id).inserted else { return nil }
                insertions.insert(newIdx)
            }
        }
        var removals = IndexSet()
        for i in seenOld.indices where !seenOld[i] {
            removals.insert(i)
        }
        return Self(removals: removals, insertions: insertions, reloads: reloads)
    }

    /// A tail append the timeline reported directly: rows `oldCount..<newCount` are new and
    /// every older row is unchanged, so nothing before them is scanned.
    static func tailAppend(oldCount: Int, newCount: Int) -> Self {
        Self(removals: IndexSet(), insertions: IndexSet(integersIn: oldCount..<max(oldCount, newCount)), reloads: IndexSet())
    }

    /// Live tail append: `new` keeps every old row in place and adds rows after them. Same
    /// result as the general diff, without hashing every row into a dictionary. Row equality
    /// on unchanged rows is cheap because their storage is shared with `old`.
    private static func appendPlan(old: [TimelineItem], new: [TimelineItem]) -> Self? {
        guard old.count < new.count, let last = old.last, new[old.count - 1].id == last.id else { return nil }
        var tailIDs = Set<TimelineItem.ID>(minimumCapacity: new.count - old.count)
        for item in new[old.count...] {
            guard tailIDs.insert(item.id).inserted else { return nil }
        }
        var reloads = IndexSet()
        for i in old.indices {
            guard old[i].id == new[i].id, !tailIDs.contains(old[i].id) else { return nil }
            if old[i] != new[i] { reloads.insert(i) }
        }
        return Self(removals: IndexSet(), insertions: IndexSet(integersIn: old.count..<new.count), reloads: reloads)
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
