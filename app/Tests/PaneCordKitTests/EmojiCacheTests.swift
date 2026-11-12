import AppKit
import Testing
@testable import PaneCordKit

@MainActor @Suite struct EmojiCacheTests {
    private func emoji(_ id: UInt64) -> CustomEmoji {
        CustomEmoji(id: id, name: "synthetic", animated: false,
                    url: URL(string: "https://cdn.discordapp.com/emojis/\(id).png"))
    }
    private func loaded(_ cost: Int = 4) -> EmojiStore.Loaded {
        .init(image: NSImage(size: NSSize(width: 1, height: 1)), cost: cost)
    }
    private func settle(_ store: EmojiStore) async {
        for _ in 0..<1000 {
            if store.pendingCount == 0 { return }
            await Task.yield()
        }
        Issue.record("Synthetic loader did not finish")
    }

    private func waitUntil(_ predicate: () -> Bool) async {
        for _ in 0..<1000 {
            if predicate() { return }
            await Task.yield()
        }
        Issue.record("Synthetic loader did not reach its gate")
    }

    @Test func countCostAndLRUEviction() {
        let generation = UUID()
        var calls = 0
        let store = EmojiStore(countLimit: 2, costLimit: 100, session: { generation },
                               isCurrent: { $0 == generation }, cached: { _, _ in
            calls += 1
            return loaded()
        }, loader: { _, _ in nil })
        let first = store.image(emoji(1), points: 20)
        _ = store.image(emoji(2), points: 20)
        #expect(store.image(emoji(1), points: 20) === first)
        _ = store.image(emoji(3), points: 20)
        #expect(store.cachedCount == 2 && store.cachedCost == 8)
        #expect(store.image(emoji(1), points: 20) === first)
        _ = store.image(emoji(2), points: 20)
        #expect(calls == 4)
        let costBound = EmojiStore(countLimit: 10, costLimit: 5, session: { generation },
                                   isCurrent: { _ in true }, cached: { _, _ in loaded() },
                                   loader: { _, _ in nil })
        _ = costBound.image(emoji(1), points: 20)
        _ = costBound.image(emoji(2), points: 20)
        #expect(costBound.cachedCount == 1 && costBound.cachedCost == 4)
        let oversized = EmojiStore(costLimit: 3, session: { generation }, isCurrent: { _ in true },
                                  cached: { _, _ in loaded() }, loader: { _, _ in nil })
        _ = oversized.image(emoji(1), points: 20)
        #expect(oversized.cachedCount == 0)
    }

    @Test func failureRetriesAndConcurrentRequestsCoalesce() async {
        let generation = UUID()
        var calls = 0
        let store = EmojiStore(session: { generation }, isCurrent: { _ in true }, cached: { _, _ in nil },
                               loader: { _, _ in
            calls += 1
            await Task.yield()
            return calls == 1 ? nil : loaded()
        })
        _ = store.image(emoji(1), points: 20)
        _ = store.image(emoji(1), points: 20)
        #expect(store.pendingCount == 1)
        await settle(store)
        #expect(calls == 1 && store.cachedCount == 0)
        _ = store.image(emoji(1), points: 20)
        await settle(store)
        #expect(calls == 2 && store.cachedCount == 1)
    }

    @Test func sessionSwitchRejectsLateResultAndClearsHits() async {
        var generation: UUID? = UUID()
        var continuations: [CheckedContinuation<EmojiStore.Loaded?, Never>] = []
        let store = EmojiStore(session: { generation }, isCurrent: { $0 != nil && $0 == generation },
                               cached: { _, _ in nil }, loader: { _, _ in
            await withCheckedContinuation { continuations.append($0) }
        })
        _ = store.image(emoji(1), points: 20)
        await waitUntil { continuations.count == 1 }
        generation = UUID()
        _ = store.image(emoji(1), points: 20)
        await waitUntil { continuations.count == 2 }
        continuations[0].resume(returning: loaded())
        for _ in 0..<10 { await Task.yield() }
        #expect(store.cachedCount == 0 && store.pendingCount == 1)
        continuations[1].resume(returning: loaded())
        await settle(store)
        #expect(store.cachedCount == 1)
        generation = nil
        _ = store.image(emoji(1), points: 20)
        #expect(store.cachedCount == 0 && store.pendingCount == 0)
    }

    @Test func pendingBudgetAndExplicitTeardownCancelConsumers() async {
        let generation = UUID()
        var continuations: [CheckedContinuation<EmojiStore.Loaded?, Never>] = []
        let store = EmojiStore(pendingLimit: 1, session: { generation }, isCurrent: { _ in true },
                               cached: { _, _ in nil }, loader: { _, _ in
            await withCheckedContinuation { continuations.append($0) }
        })
        _ = store.image(emoji(1), points: 20)
        await waitUntil { !continuations.isEmpty }
        _ = store.image(emoji(2), points: 20)
        await waitUntil { continuations.count == 2 }
        #expect(store.pendingCount == 1)
        store.clear()
        continuations.forEach { $0.resume(returning: loaded()) }
        for _ in 0..<10 { await Task.yield() }
        #expect(store.pendingCount == 0 && store.cachedCount == 0)
    }
    @Test func localMockNeedsNoSessionAndStoreDeinitCancels() async {
        let mock = CustomEmoji(id: 1, name: "fixture", animated: false,
                               url: URL(string: "panecord-mock://emoji/1"))
        var continuation: CheckedContinuation<EmojiStore.Loaded?, Never>?
        var cancelled = false
        var store: EmojiStore? = EmojiStore(session: { nil }, isCurrent: { _ in false },
                                           cached: { _, _ in nil }, loader: { _, _ in
            let result = await withCheckedContinuation { continuation = $0 }
            cancelled = Task.isCancelled
            return result
        })
        weak let weakStore = store
        _ = store?.image(mock, points: 20)
        await waitUntil { continuation != nil }
        store = nil
        #expect(weakStore == nil)
        continuation?.resume(returning: loaded())
        await waitUntil { cancelled }
        #expect(cancelled)
    }

}
