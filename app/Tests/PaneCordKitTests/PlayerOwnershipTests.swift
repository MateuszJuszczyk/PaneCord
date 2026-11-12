import Foundation
import Testing
@testable import PaneCordKit

@Suite @MainActor struct PlayerOwnershipTests {
    @Test func mockPlaybackUsesLocalLoaderWithoutAccountOwner() async {
        let mock = URL(string: "panecord-mock://video/synthetic")!
        let local = URL(fileURLWithPath: "/tmp/synthetic-mock-video")
        var requested: [URL] = []
        let (installed, continuation) = AsyncStream<URL?>.makeStream()
        var iterator = installed.makeAsyncIterator()
        let ownership = playerOwnership(mockPlayable: { url in requested.append(url); return local }, teardown: {})
        ownership.load(mock, owner: nil) { continuation.yield($0) }
        let result = await iterator.next()
        #expect(result == .some(local))
        #expect(requested == [mock])
        ownership.stop()
        continuation.finish()
    }

    @Test func teardownPrecedesLastLeaseRelease() async {
        var events: [String] = []
        let ownership = PlayerOwnership(loader: { _, _ in
            MediaFileLease(url: URL(fileURLWithPath: "/tmp/test-video")) { MainActor.assumeIsolated { events.append("lease") } }
        }, current: { _ in true }, teardown: { events.append("teardown") })
        ownership.load(URL(string: "https://cdn.discordapp.com/a")!, owner: UUID()) { _ in events.append("install") }
        for _ in 0..<20 where !events.contains("install") { await Task.yield() }
        ownership.stop()
        #expect(events.suffix(2) == ["teardown", "lease"])
    }

    @Test func changingSourceRejectsPendingResult() async {
        let gate = OwnershipGate()
        var installed: [String] = []
        let ownership = PlayerOwnership(loader: { url, _ in
            if url.lastPathComponent == "old" { return await gate.wait() }
            return MediaFileLease(url: URL(fileURLWithPath: "/tmp/new"), cleanup: {})
        }, current: { _ in true }, teardown: {})
        ownership.load(URL(string: "https://cdn.discordapp.com/old")!, owner: UUID()) { _ in installed.append("old") }
        await gate.entered()
        ownership.load(URL(string: "https://cdn.discordapp.com/new")!, owner: UUID()) { _ in installed.append("new") }
        await gate.open()
        for _ in 0..<20 where !installed.contains("new") { await Task.yield() }
        #expect(installed == ["new"])
        ownership.stop()
    }

    @Test func staleCompletionCannotInstall() async {
        let gate = OwnershipGate()
        var installed = false
        let ownership = PlayerOwnership(loader: { _, _ in await gate.wait() }, current: { _ in true }, teardown: {})
        ownership.load(URL(string: "https://cdn.discordapp.com/a")!, owner: UUID()) { _ in installed = true }
        await gate.entered()
        ownership.stop()
        await gate.open()
        for _ in 0..<10 { await Task.yield() }
        #expect(!installed)
    }
}

private actor OwnershipGate {
    private var continuation: CheckedContinuation<MediaFileLease?, Never>?
    private var waiting: CheckedContinuation<Void, Never>?
    func wait() async -> MediaFileLease? {
        await withCheckedContinuation { continuation in
            self.continuation = continuation; waiting?.resume(); waiting = nil
        }
    }
    func entered() async {
        if continuation != nil { return }
        await withCheckedContinuation { waiting = $0 }
    }
    func open() { continuation?.resume(returning: MediaFileLease(url: URL(fileURLWithPath: "/tmp/test-video"), cleanup: {})); continuation = nil }
}
