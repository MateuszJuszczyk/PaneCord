import Foundation

/// Tag selection for a forum's post list.
///
/// An empty selection shows every post. Otherwise a post is shown when it
/// carries at least one of the selected tags, which is how Discord's own forum
/// filter behaves: picking two tags widens the list rather than narrowing it.
struct ForumTagFilter: Equatable, Sendable {
    private(set) var selected: Set<Snowflake> = []
    var isActive: Bool { !selected.isEmpty }
    var count: Int { selected.count }
    mutating func toggle(_ tag: Snowflake) {
        if selected.contains(tag) { selected.remove(tag) } else { selected.insert(tag) }
    }
    mutating func clear() { selected.removeAll() }
    func matches(_ thread: Channel) -> Bool {
        selected.isEmpty || thread.appliedTags.contains { selected.contains($0) }
    }
    func apply(_ threads: [Channel]) -> [Channel] {
        selected.isEmpty ? threads : threads.filter(matches)
    }
    /// Drops selections for tags the forum no longer offers, so a stale chip
    /// cannot hide every post after the tag list changes.
    mutating func prune(available: [ForumTag]) {
        guard !selected.isEmpty else { return }
        selected.formIntersection(Set(available.map(\.id)))
    }
}
