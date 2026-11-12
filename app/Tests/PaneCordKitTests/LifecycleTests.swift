import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

@MainActor private final class FakeLifecycle: LifecycleSource {
    var receive: (@MainActor (SystemEvent) -> Void)?
    var starts = 0
    var stops = 0
    func start(_ receive: @escaping @MainActor (SystemEvent) -> Void) { starts += 1; self.receive = receive }
    func stop() { stops += 1 }
}

@Test @MainActor func lifecycleOwnsSourceAndRejectsLateCallbacks() async {
    let source = FakeLifecycle()
    let lifecycle = SessionLifecycle(source: source)
    var forwarded = 0
    lifecycle.start { _ in forwarded += 1 }
    let stale = source.receive
    lifecycle.stop()
    stale?(.didWake)
    await Task.yield()
    #expect(source.starts == 1)
    #expect(source.stops == 2)
    #expect(forwarded == 0)
    lifecycle.start { _ in forwarded += 1 }
    source.receive?(.networkChanged)
    lifecycle.stop()
    await Task.yield()
    #expect(forwarded == 0)
}

@Test @MainActor func debugHooksRequireMockMode() {
    #expect(!MockDebugHooks.allows(mock: false))
    #if DEBUG
    #expect(MockDebugHooks.allows(mock: true))
    #else
    #expect(!MockDebugHooks.allows(mock: true))
    #endif
}

@Test func networkRecoveryIgnoresInitialSnapshotAndOnlineChurn() {
    var recovery = NetworkRecovery()
    let transitions = [true, true, false, true, true].map { recovery.update($0) }
    #expect(transitions == [false, false, false, true, false])
    var offline = NetworkRecovery()
    let recoveryFromOffline = [false, true].map { offline.update($0) }
    #expect(recoveryFromOffline == [false, true])
}

private actor DebounceGate {
    let entered: AsyncStream<Void>
    private let signal: AsyncStream<Void>.Continuation
    private var pending: [CheckedContinuation<Void, Never>] = []
    init() { (entered, signal) = AsyncStream.makeStream() }
    func wait() async {
        await withCheckedContinuation { continuation in
            pending.append(continuation)
            signal.yield(())
        }
    }
    func release() { let waits = pending; pending = []; for wait in waits { wait.resume() } }
}

@Test @MainActor func lifecycleDebouncesAndCancelsPendingDelivery() async {
    let source = FakeLifecycle()
    let gate = DebounceGate()
    let lifecycle = SessionLifecycle(source: source, debounce: { await gate.wait() })
    let (delivered, signal) = AsyncStream<SystemEvent>.makeStream()
    var delivery = delivered.makeAsyncIterator()
    var entered = gate.entered.makeAsyncIterator()
    lifecycle.start { signal.yield($0) }
    source.receive?(.didWake)
    await entered.next()
    source.receive?(.networkChanged)
    await entered.next()
    await gate.release()
    guard case .networkChanged = await delivery.next() else { Issue.record("Expected coalesced recovery"); return }
    source.receive?(.didWake)
    await entered.next()
    lifecycle.stop()
    await gate.release()
    signal.finish()
    #expect(await delivery.next() == nil)
}

@Test @MainActor func lifecycleDeinitializationStopsOwnedObserver() {
    let source = FakeLifecycle()
    var lifecycle: SessionLifecycle? = SessionLifecycle(source: source)
    lifecycle?.start { _ in Issue.record("Unexpected initial lifecycle event") }
    #expect(source.starts == 1)
    lifecycle = nil
    #expect(source.stops == 2)
}
