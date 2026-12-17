import Foundation
import Observation
import Testing
@testable import PaneCordKit

@MainActor private func waitUntil(_ predicate: () -> Bool) async throws {
    for _ in 0..<200 {
        if predicate() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
}

@Test @MainActor func autoReadDebouncesAndCancelsVisibility() async throws {
    var sent: [AutoReadScheduler.Target] = []
    let scheduler = AutoReadScheduler(delay: .milliseconds(20)) { sent.append($0) }
    let a = AutoReadScheduler.Target(channel: 1, message: 10, generation: 1)
    let newer = AutoReadScheduler.Target(channel: 1, message: 11, generation: 1)
    scheduler.update(a)
    scheduler.update(nil)
    try await Task.sleep(for: .milliseconds(35))
    #expect(sent.isEmpty)
    scheduler.update(a)
    scheduler.update(newer)
    try await waitUntil { sent.count == 1 }
    #expect(sent == [newer])
    scheduler.update(nil)
    scheduler.update(newer)
    try await Task.sleep(for: .milliseconds(35))
    #expect(sent == [newer])
}

@Test @MainActor func autoReadRejectsStaleCompletionAndReset() async throws {
    var sent: [AutoReadScheduler.Target] = []
    var continuation: CheckedContinuation<Void, Never>?
    let scheduler = AutoReadScheduler(delay: .milliseconds(10)) { target in
        sent.append(target)
        if sent.count == 1 { await withCheckedContinuation { continuation = $0 } }
    }
    let a = AutoReadScheduler.Target(channel: 1, message: 10, generation: 1)
    let b = AutoReadScheduler.Target(channel: 2, message: 20, generation: 2)
    let again = AutoReadScheduler.Target(channel: 1, message: 10, generation: 3)
    scheduler.update(a)
    try await waitUntil { continuation != nil }
    scheduler.update(b)
    scheduler.update(again)
    continuation?.resume()
    try await waitUntil { sent.count == 2 }
    #expect(sent == [a, again])
    scheduler.reset()
    scheduler.update(b)
    scheduler.reset()
    try await Task.sleep(for: .milliseconds(25))
    #expect(sent == [a, again])
}

@Test @MainActor func autoReadRetriesFailureOnlyOnceAndCanCancelRetry() async throws {
    enum Failure: Error { case network }
    @MainActor final class Ref { var scheduler: AutoReadScheduler? }
    let ref = Ref()
    var attempts = 0
    let scheduler = AutoReadScheduler(delay: .milliseconds(10)) { _ in
        attempts += 1
        if attempts == 3 { ref.scheduler?.update(nil) }
        throw Failure.network
    }
    ref.scheduler = scheduler
    let target = AutoReadScheduler.Target(channel: 1, message: 10, generation: 1)
    scheduler.update(target)
    try await waitUntil { attempts == 2 }
    #expect(attempts == 2)
    try await Task.sleep(for: .milliseconds(30))
    #expect(attempts == 2)
    scheduler.update(nil)
    scheduler.update(target)
    try await waitUntil { attempts == 3 }
    try await Task.sleep(for: .milliseconds(25))
    #expect(attempts == 3)
}

@Test @MainActor func autoReadRequiresDisplayedNewestAndKnownMarker() {
    #expect(!AutoReadScheduler.eligible(visible: 20, latest: 20, known: true, acknowledged: 10, appActive: false))
    #expect(!AutoReadScheduler.eligible(visible: 20, latest: 20, known: true, acknowledged: 10, windowKey: false))
    #expect(AutoReadScheduler.eligible(visible: 20, latest: 20, known: true, acknowledged: 10))
    #expect(!AutoReadScheduler.eligible(visible: nil, latest: 20, known: true, acknowledged: 10))
    #expect(!AutoReadScheduler.eligible(visible: 20, latest: 21, known: true, acknowledged: 10))
    #expect(!AutoReadScheduler.eligible(visible: 20, latest: nil, known: true, acknowledged: 10))
    #expect(!AutoReadScheduler.eligible(visible: 20, latest: 20, known: false, acknowledged: 10))
    #expect(!AutoReadScheduler.eligible(visible: 20, latest: 20, known: true, acknowledged: nil))
    #expect(!AutoReadScheduler.eligible(visible: 20, latest: 20, known: true, acknowledged: 20))
}

@Test @MainActor func autoReadCanAcknowledgeAgainAfterServerConfirmationAndManualUnread() async throws {
    var sent = 0
    let scheduler = AutoReadScheduler(delay: .milliseconds(10)) { _ in sent += 1 }
    let target = AutoReadScheduler.Target(channel: 1, message: 20, generation: 1)
    scheduler.update(target)
    try await waitUntil { sent == 1 }
    scheduler.update(nil)
    scheduler.update(target)
    try await Task.sleep(for: .milliseconds(25))
    #expect(sent == 1)
    scheduler.observeAcknowledged(channel: 1, message: 20)
    scheduler.update(nil)
    scheduler.update(.init(channel: 1, message: 20, generation: 2))
    try await waitUntil { sent == 2 }
    #expect(sent == 2)
}

@Test @MainActor func detachedTableNeverReportsAnAutomaticReadTarget() async {
    let controller = MessageListController()
    var reported = false
    await withCheckedContinuation { continuation in
        controller.onVisibleNewest = { message, window in
            guard !reported else { return }
            reported = true
            #expect(message == nil && window == nil)
            continuation.resume()
        }
        controller.queueVisibilityReport()
    }
    #expect(reported)
}

@MainActor @Observable
private final class LazyAutoReadOwner {
    var sent: [AutoReadScheduler.Target] = []
    @ObservationIgnored lazy var scheduler = AutoReadScheduler(delay: .milliseconds(10)) { [weak self] target in
        MainActor.assertIsolated()
        guard let self else { return }
        self.record(target)
    }
    private func record(_ target: AutoReadScheduler.Target) {
        sent.append(target)
    }
}

@Test @MainActor func autoReadSendRunsOnMainActorFromLazyProperty() async throws {
    let owner = LazyAutoReadOwner()
    let target = AutoReadScheduler.Target(channel: 1, message: 10, generation: 1)
    owner.scheduler.update(target)
    try await waitUntil { owner.sent == [target] }
    #expect(owner.sent == [target])
}
