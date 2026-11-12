import Foundation
import Testing
@testable import PaneCordKit

private actor DownloadGate {
    var continuation: CheckedContinuation<Data?, Never>?
    var started = false
    func download() async -> Data? {
        started = true
        return await withCheckedContinuation { continuation = $0 }
    }
    func finish() { continuation?.resume(returning: Data([1, 2, 3])); continuation = nil }
}

@Suite struct MediaPrivacyTests {
    let url = URL(string: "https://cdn.discordapp.com/attachments/111/222/synthetic.png")!

    @Test func logoutAndSwitchRejectUncooperativeLateDownload() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = DownloadGate()
        let pipeline = MediaPipeline(cacheRoot: root, downloader: { _, _ in await gate.download() })
        pipeline.beginAccount()
        let first = pipeline.sessionID
        let work = Task { await pipeline.originalData(for: url) }
        while !(await gate.started) { await Task.yield() }
        pipeline.endAccount()
        pipeline.beginAccount()
        #expect(!pipeline.isCurrent(first))
        await gate.finish()
        #expect(await work.value == nil)
        await pipeline.waitForDiskOperations()
        let directories = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        #expect(directories.isEmpty) // New namespaces are created lazily, not by beginAccount.
        pipeline.endAccount()
        await pipeline.waitForDiskOperations()
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test func expirationPrecedesDiskAndAccountReuseIsImpossible() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let pipeline = MediaPipeline(cacheRoot: root, downloader: { _, _ in Data([7]) })
        pipeline.beginAccount()
        #expect(await pipeline.originalData(for: url) == Data([7]))
        let expired = URL(string: url.absoluteString + "?ex=1")!
        #expect(await pipeline.originalData(for: expired) == nil)
        let old = try FileManager.default.contentsOfDirectory(atPath: root.path)
        pipeline.beginAccount()
        await pipeline.waitForDiskOperations()
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        #expect(await pipeline.originalData(for: url) == Data([7]))
        let new = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(old != new)
        #expect(new.count == 1)
        pipeline.endAccount()
        await pipeline.waitForDiskOperations()
        #expect(await pipeline.originalData(for: url) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test func logoutWhileWriteIsPendingCannotRecreateDirectory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = DownloadGate()
        let pipeline = MediaPipeline(cacheRoot: root, downloader: { _, _ in Data([8]) }, beforeCacheWrite: { _ = await gate.download() })
        pipeline.beginAccount()
        let task = Task { await pipeline.originalData(for: url) }
        while !(await gate.started) { await Task.yield() }
        pipeline.endAccount()
        await gate.finish()
        #expect(await task.value == nil)
        await pipeline.waitForDiskOperations()
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test func decodedMemoryIsClearedAndOwnershipExpires() async throws {
        let bytes = try #require(MockMedia.data(for: MockMedia.url("image", "synthetic", ["w": "32", "h": "32"])))
        let pipeline = MediaPipeline(diskCache: false, downloader: { _, _ in bytes })
        pipeline.beginAccount()
        let owner = pipeline.sessionID
        let request = MediaRequest(url: url, maxPixel: 32, animated: false)
        #expect(await pipeline.image(request) != nil)
        #expect(pipeline.cached(request) != nil)
        pipeline.endAccount()
        #expect(pipeline.cached(request) == nil)
        #expect(!pipeline.isCurrent(owner))
        pipeline.beginAccount()
        #expect(pipeline.cached(request) == nil)
        #expect(!pipeline.isCurrent(owner))
        pipeline.endAccount()
    }

    @Test func callerCancellationRejectsLateBytes() async {
        let gate = DownloadGate()
        let pipeline = MediaPipeline(diskCache: false, downloader: { _, _ in await gate.download() })
        pipeline.beginAccount()
        let task = Task { await pipeline.originalData(for: url) }
        while !(await gate.started) { await Task.yield() }
        task.cancel()
        await gate.finish()
        #expect(await task.value == nil)
        pipeline.endAccount()
    }
}
