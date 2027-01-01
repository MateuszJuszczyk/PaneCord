import AppKit
import ImageIO
import Testing
@testable import PaneCordKit

private actor MediaBudgetDownloadProbe {
    var started = 0
    var active = 0
    var peak = 0
    var cancelled = 0
    var released = false
    let bytes: Data
    init(bytes: Data = Data([1])) { self.bytes = bytes }
    func download() async -> Data? {
        started += 1
        active += 1
        peak = max(peak, active)
        defer { active -= 1 }
        while !released {
            do { try await Task.sleep(for: .milliseconds(2)) }
            catch { cancelled += 1; return nil }
        }
        return bytes
    }
    func release() { released = true }
}

@Suite struct MediaBudgetTests {
    private let url = URL(string: "https://cdn.discordapp.com/attachments/111/222/budget.png")!

    private func wait(_ predicate: () async -> Bool) async throws {
        for _ in 0..<2_000 {
            if await predicate() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        throw CocoaError(.coderInvalidValue)
    }

    @Test func sharedCancellationKeepsRemainingConsumer() async throws {
        let bytes = try #require(MockMedia.data(for: MockMedia.url("image", "budget", ["w": "32", "h": "32"])))
        let probe = MediaBudgetDownloadProbe(bytes: bytes)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("panecord-media-budget-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let pipeline = MediaPipeline(cacheRoot: root, downloader: { _, _ in await probe.download() })
        pipeline.beginAccount()
        defer { pipeline.endAccount() }
        let request = MediaRequest(url: url, maxPixel: 32, animated: false)
        let first = Task { await pipeline.image(request) }
        let second = Task { await pipeline.image(request) }
        try await wait {
            let started = await probe.started
            return pipeline.imageConsumerCount == 2 && started == 1
        }
        first.cancel()
        try await wait { pipeline.imageConsumerCount == 1 }
        #expect(await probe.cancelled == 0)
        await probe.release()
        #expect(await first.value == nil)
        #expect(await second.value != nil)
        #expect(await probe.started == 1)
    }

    @Test func lastConsumerAndTeardownCancelDownload() async throws {
        for teardown in [false, true] {
            let probe = MediaBudgetDownloadProbe()
            let pipeline = MediaPipeline(diskCache: false, downloader: { _, _ in await probe.download() })
            pipeline.beginAccount()
            let request = MediaRequest(url: url, maxPixel: 32, animated: false)
            let task = Task { await pipeline.image(request) }
            try await wait { await probe.started == 1 }
            if teardown { pipeline.endAccount() } else { task.cancel() }
            try await wait { await probe.cancelled == 1 }
            #expect(await task.value == nil)
            #expect(pipeline.cached(request) == nil)
            pipeline.endAccount()
        }
    }

    @Test func concurrentDownloadsAreBoundedAndQueuedCancellationDoesNotStart() async throws {
        let probe = MediaBudgetDownloadProbe()
        let pipeline = MediaPipeline(diskCache: false, downloader: { _, _ in await probe.download() }, downloadLimit: 2)
        pipeline.beginAccount()
        defer { pipeline.endAccount() }
        let first = Task { await pipeline.originalData(for: url.appendingPathComponent("first")) }
        let second = Task { await pipeline.originalData(for: url.appendingPathComponent("second")) }
        try await wait { await probe.started == 2 }
        let queued = Task { await pipeline.originalData(for: url.appendingPathComponent("queued")) }
        try await wait { pipeline.byteConsumerCount == 3 }
        // Give the registered third request time to attempt acquisition while permits stay held.
        try await Task.sleep(for: .milliseconds(20))
        #expect(await probe.started == 2)
        queued.cancel()
        #expect(await queued.value == nil)
        #expect(await probe.started == 2)
        first.cancel()
        second.cancel()
        #expect(await first.value == nil)
        #expect(await second.value == nil)
        #expect(await probe.peak == 2)
    }

    @Test func releasedDownloadSlotWakesQueuedConsumer() async throws {
        let probe = MediaBudgetDownloadProbe()
        let pipeline = MediaPipeline(diskCache: false, downloader: { _, _ in await probe.download() }, downloadLimit: 1)
        pipeline.beginAccount()
        defer { pipeline.endAccount() }
        let first = Task { await pipeline.originalData(for: url.appendingPathComponent("first")) }
        try await wait { await probe.started == 1 }
        let queued = Task { await pipeline.originalData(for: url.appendingPathComponent("next")) }
        try await wait { pipeline.byteConsumerCount == 2 }
        await probe.release()
        #expect(await first.value == Data([1]))
        #expect(await queued.value == Data([1]))
        #expect(await probe.started == 2)
        #expect(await probe.peak == 1)
    }

    @Test func animatedFramesShareBudgetAndReleaseWithLastDecodedOwner() throws {
        let context = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8,
                                            bytesPerRow: 256, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let frame = try #require(context.makeImage())
        let bytes = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(bytes, "com.compuserve.gif" as CFString, 4, nil))
        for _ in 0..<4 { CGImageDestinationAddImage(destination, frame, nil) }
        #expect(CGImageDestinationFinalize(destination))
        let partialBudget = AnimationFrameBudget(limit: 2 * 64 * 64 * 4)
        let partialFallback = MediaPipeline.decode(bytes as Data, maxPixel: 64, animated: true, frameBudget: partialBudget)
        // An animation that finds no room is decoded while it plays. It used to become a still picture.
        #expect(partialFallback?.isAnimated == true && partialFallback?.frames.count == 1)
        #expect(partialBudget.usedBytes == 0)
        let budget = AnimationFrameBudget(limit: 4 * 64 * 64 * 4)
        var decoded = MediaPipeline.decode(bytes as Data, maxPixel: 64, animated: true, frameBudget: budget)
        #expect(decoded?.isAnimated == true)
        #expect(budget.usedBytes > 0 && budget.usedBytes <= budget.limit)
        var otherOwner = decoded
        decoded = nil
        #expect(budget.usedBytes > 0)
        let fallback = MediaPipeline.decode(bytes as Data, maxPixel: 64, animated: true, frameBudget: budget)
        #expect(fallback?.isAnimated == true && fallback?.stream?.delays.count == 4)
        #expect(otherOwner?.frames.count == 4)
        otherOwner = nil
        #expect(budget.usedBytes == 0)
        #expect(MediaPipeline.decode(bytes as Data, maxPixel: 64, animated: true, frameBudget: budget)?.isAnimated == true)
        #expect(budget.usedBytes == 0)
    }
}
