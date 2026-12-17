import Foundation

/// One cancellable debounce and one request at a time, scoped to a model/session.
@MainActor
final class AutoReadScheduler {
    static func eligible(visible: Snowflake?, latest: Snowflake?, known: Bool, acknowledged: Snowflake?, appActive: Bool = true, windowKey: Bool = true) -> Bool {
        guard appActive, windowKey, let visible, let latest, known, let acknowledged else { return false }
        return visible == latest && acknowledged < latest
    }
    struct Target: Equatable {
        let channel: Snowflake
        let message: Snowflake
        let generation: UInt64
    }
    private let delay: Duration
    private let send: @MainActor (Target) async throws -> Void
    private var desired: Target?
    private var accepted: [Snowflake: Snowflake] = [:]
    private var acceptedOrder: [Snowflake] = []
    private var timer: Task<Void, Never>?
    private var inFlight = false
    private var epoch: UInt64 = 0
    private var failures = 0

    init(delay: Duration = .milliseconds(750), send: @escaping @MainActor (Target) async throws -> Void) {
        self.delay = delay
        self.send = send
    }
    func update(_ target: Target?) {
        guard desired != target else { return }
        desired = target
        timer?.cancel(); timer = nil
        failures = 0
        schedule()
    }
    func observeAcknowledged(channel: Snowflake, message: Snowflake) {
        guard let pending = accepted[channel], message >= pending else { return }
        accepted.removeValue(forKey: channel); acceptedOrder.removeAll { $0 == channel }
    }
    func reset() {
        epoch &+= 1
        desired = nil
        accepted.removeAll(); acceptedOrder.removeAll()
        timer?.cancel(); timer = nil
        failures = 0
    }
    private func schedule() {
        guard !inFlight, let target = desired, accepted[target.channel].map({ $0 >= target.message }) != true else { return }
        let ticket = epoch
        timer = Task { [weak self] in
            guard let self else { return }
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled, epoch == ticket, desired == target else { return }
            timer = nil
            inFlight = true
            do {
                try await send(target)
                inFlight = false
                guard epoch == ticket else { schedule(); return }
                if desired == target {
                    accepted[target.channel] = max(accepted[target.channel] ?? target.message, target.message)
                    acceptedOrder.removeAll { $0 == target.channel }; acceptedOrder.append(target.channel)
                    if acceptedOrder.count > 256 { accepted.removeValue(forKey: acceptedOrder.removeFirst()) }
                }
                failures = 0
            } catch {
                inFlight = false
                guard epoch == ticket else { schedule(); return }
                failures += 1
            }
            // At most one automatic retry; a new eligibility transition starts a fresh burst.
            if desired != target || failures <= 1 { schedule() }
        }
    }
    deinit { timer?.cancel() }
}
