import Foundation

@MainActor final class TypingStateStore {
    static let lifetime: Duration = .seconds(9)
    private let now: () -> ContinuousClock.Instant
    private let duration: Duration
    init(lifetime: Duration = .seconds(9), now: @escaping () -> ContinuousClock.Instant = { ContinuousClock().now }) { self.now = now; self.duration = lifetime }
    private var deadlines: [Snowflake: ContinuousClock.Instant] = [:]
    var ids: [Snowflake] { deadlines.keys.sorted() }
    func pulse(_ ids: [Snowflake], excluding own: Snowflake?) {
        let deadline = now().advanced(by: duration)
        for id in ids where id != own {
            if deadlines[id] != nil || deadlines.count < 256 { deadlines[id] = deadline }
        }
    }
    func remove(_ id: Snowflake) { deadlines.removeValue(forKey: id) }
    func reset() { deadlines.removeAll() }
    func expire(at now: ContinuousClock.Instant) { deadlines = deadlines.filter { $0.value > now } }
    var nextDeadline: ContinuousClock.Instant? { deadlines.values.min() }
}
