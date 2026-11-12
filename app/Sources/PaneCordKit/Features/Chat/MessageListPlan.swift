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
