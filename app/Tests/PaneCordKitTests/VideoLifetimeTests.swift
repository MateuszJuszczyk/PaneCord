import AVFoundation
import Foundation
import Testing
@testable import PaneCordKit

@Suite struct VideoLifetimeTests {
    private let url = URL(string: "https://cdn.discordapp.com/attachments/1/2/video.mp4")!

    @Test func leaseSurvivesCachePurgeAndReleaseDeletesFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let pipeline = MediaPipeline(cacheRoot: root, downloader: { _, _ in Data([1, 2, 3]) })
        pipeline.beginAccount()
        let owner = try #require(pipeline.sessionID)
        let lease = try #require(await pipeline.playbackLease(for: url, owner: owner))
        try FileManager.default.removeItem(at: root.appendingPathComponent(owner.uuidString))
        #expect(try Data(contentsOf: lease.url) == Data([1, 2, 3]))
        lease.release()
        await pipeline.waitForDiskOperations()
        #expect(!FileManager.default.fileExists(atPath: lease.url.path))
        pipeline.endAccount()
    }

    /// The file has no extension, and no video played because nothing told the player what it is.
    @MainActor @Test func aLeasedVideoCanBePlayed() async throws {
        let movie = try #require(await MockMedia.videoFile(for: URL(string: "panecord-mock://video/lease?w=64&h=36")!))
        let bytes = try Data(contentsOf: movie)
        let pipeline = MediaPipeline(diskCache: false, downloader: { _, _ in bytes })
        pipeline.beginAccount()
        defer { pipeline.endAccount() }
        let owner = try #require(pipeline.sessionID)
        let lease = try #require(await pipeline.playbackLease(for: url, owner: owner))
        #expect(lease.url.pathExtension.isEmpty)
        let asset = AVPlayerItem(leased: lease.url).asset
        #expect(try await asset.load(.isPlayable))
        #expect(try await asset.loadTracks(withMediaType: .video).count == 1)
    }

    @Test func logoutPurgesLeasedFileAndRejectsOldOwner() async throws {
        let pipeline = MediaPipeline(diskCache: false, downloader: { _, _ in Data([4]) })
        pipeline.beginAccount()
        let owner = try #require(pipeline.sessionID)
        let lease = try #require(await pipeline.playbackLease(for: url, owner: owner))
        pipeline.endAccount()
        await pipeline.waitForDiskOperations()
        #expect(!FileManager.default.fileExists(atPath: lease.url.path))
        pipeline.beginAccount()
        #expect(await pipeline.playbackLease(for: url, owner: owner) == nil)
        lease.release()
        pipeline.endAccount()
    }

    @Test func cancelledConsumerCannotPublishLease() async throws {
        let gate = VideoGate()
        let pipeline = MediaPipeline(diskCache: false, downloader: { _, _ in await gate.wait() })
        pipeline.beginAccount()
        let owner = try #require(pipeline.sessionID)
        let task = Task { await pipeline.playbackLease(for: url, owner: owner) }
        await gate.entered()
        task.cancel()
        await gate.open()
        #expect(await task.value == nil)
        pipeline.endAccount()
        await pipeline.waitForDiskOperations()
    }

    @Test func lateDownloadAfterLogoutCannotPublishFileOrCache() async throws {
        let gate = VideoGate()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let pipeline = MediaPipeline(cacheRoot: root, downloader: { _, _ in await gate.wait() })
        pipeline.beginAccount()
        let owner = try #require(pipeline.sessionID)
        let task = Task { await pipeline.playbackLease(for: url, owner: owner) }
        await gate.entered()
        pipeline.endAccount()
        await gate.open()
        #expect(await task.value == nil)
        await pipeline.waitForDiskOperations()
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(owner.uuidString).path))
    }
}

private actor VideoGate {
    private var waiter: CheckedContinuation<Data?, Never>?
    private var enteredWaiter: CheckedContinuation<Void, Never>?
    func wait() async -> Data? {
        await withCheckedContinuation { continuation in
            waiter = continuation
            enteredWaiter?.resume()
            enteredWaiter = nil
        }
    }
    func entered() async {
        if waiter != nil { return }
        await withCheckedContinuation { enteredWaiter = $0 }
    }
    func open() { waiter?.resume(returning: Data([5])); waiter = nil }
}

extension VideoLifetimeTests {
    @Test func capacityReturnsAfterReleaseAndLogout() async throws {
        let pipeline = MediaPipeline(diskCache: false, downloader: { _, _ in Data([1]) })
        pipeline.beginAccount()
        let owner = try #require(pipeline.sessionID)
        var leases: [MediaFileLease] = []
        for _ in 0..<8 { leases.append(try #require(await pipeline.playbackLease(for: url, owner: owner))) }
        #expect(await pipeline.playbackLease(for: url, owner: owner) == nil)
        leases.removeLast().release()
        #expect(await pipeline.playbackLease(for: url, owner: owner) != nil)
        pipeline.endAccount()
        pipeline.beginAccount()
        let next = try #require(pipeline.sessionID)
        #expect(await pipeline.playbackLease(for: url, owner: next) != nil)
        pipeline.endAccount()
    }
}
