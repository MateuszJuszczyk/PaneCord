import Foundation
import Testing
@testable import PaneCordKit

/// A deterministic filesystem-operation gate: never blocks the test's executor.
private final class MediaDiskGate: @unchecked Sendable {
    private let lock = NSLock()
    private let release = DispatchSemaphore(value: 0)
    private var armed: String?
    private var entered = false
    private var waiter: CheckedContinuation<Void, Never>?

    func arm(_ operation: String) { lock.withLock { armed = operation; entered = false } }
    func operation(_ operation: String) {
        let block = lock.withLock {
            guard armed == operation else { return false }
            armed = nil
            entered = true
            waiter?.resume()
            waiter = nil
            return true
        }
        if block { release.wait() }
    }
    func waitUntilEntered() async {
        await withCheckedContinuation { continuation in
            lock.withLock {
                if entered { continuation.resume() } else { waiter = continuation }
            }
        }
    }
    func open() { release.signal() }
}

private actor MediaDiskDownloadCounter {
    private var value: UInt8 = 21
    func next() -> Data { value += 1; return Data([value]) }
}

@Suite struct MediaDiskConcurrencyTests {
    private let url = URL(string: "https://cdn.discordapp.com/attachments/111/222/offline.bin")!

    @Test func logoutBeforeQueuedWriteRejectsBytesAndPurges() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("media-disk-write-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = MediaDiskGate()
        gate.arm("write")
        let pipeline = MediaPipeline(cacheRoot: root, downloader: { _, _ in Data([11]) }, diskOperation: gate.operation)
        pipeline.beginAccount()
        let work = Task { await pipeline.originalData(for: url) }
        await gate.waitUntilEntered()
        // These synchronous calls must complete while the disk queue is gated.
        let owner = pipeline.sessionID
        pipeline.endAccount()
        #expect(!pipeline.isCurrent(owner))
        #expect(pipeline.cached(MediaRequest(url: url, maxPixel: 32, animated: false)) == nil)
        gate.open()
        #expect(await work.value == nil)
        await pipeline.waitForDiskOperations()
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test func logoutDuringReadRejectsHitAndNewSessionOwnsIndependentBytes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("media-disk-read-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = MediaDiskGate()
        let counter = MediaDiskDownloadCounter()
        let pipeline = MediaPipeline(cacheRoot: root, downloader: { _, _ in await counter.next() }, diskOperation: gate.operation)
        pipeline.beginAccount()
        let old = try #require(pipeline.sessionID)
        #expect(await pipeline.originalData(for: url) == Data([22]))
        gate.arm("readComplete")
        let oldRead = Task { await pipeline.originalData(for: url) }
        await gate.waitUntilEntered()
        pipeline.endAccount()
        pipeline.beginAccount()
        let fresh = try #require(pipeline.sessionID)
        #expect(old != fresh)
        let newRead = Task { await pipeline.originalData(for: url) }
        gate.open()
        #expect(await oldRead.value == nil)
        #expect(await newRead.value == Data([23]))
        await pipeline.waitForDiskOperations()
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(old.uuidString).path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [fresh.uuidString])
        pipeline.endAccount()
        await pipeline.waitForDiskOperations()
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test func expirationNeverSubmitsDiskRead() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("media-disk-expiry-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let pipeline = MediaPipeline(cacheRoot: root, downloader: { _, _ in
            Issue.record("Expired URL must not download")
            return nil
        }, diskOperation: { _ in Issue.record("Expired URL must not access disk") })
        pipeline.beginAccount()
        let expired = URL(string: url.absoluteString + "?ex=1")!
        #expect(await pipeline.originalData(for: expired) == nil)
        // No directory is created until valid media actually accesses disk.
        #expect(!FileManager.default.fileExists(atPath: root.path))
        // The cleanup event itself is valid, so don't explicitly end this instrumented pipeline.
    }
}

private final class GatedFakeMediaDisk: MediaDiskStore, @unchecked Sendable {
    let gate = MediaDiskGate()
    private let lock = NSLock()
    private var bytes: [String: Data] = [:]
    private var operations: [String] = []
    var snapshot: ([String: Data], [String]) { lock.withLock { (bytes, operations) } }
    func read(_ key: String) -> Data? { lock.withLock { bytes[key] } }
    func write(_ key: String, _ data: Data) {
        gate.operation("write")
        lock.withLock { bytes[key] = data; operations.append("write") }
    }
    func purge() { lock.withLock { bytes.removeAll(); operations.append("purge") } }
}

extension MediaDiskConcurrencyTests {
    @Test func purgeFollowsAlreadyRunningWrite() async {
        let fake = GatedFakeMediaDisk()
        fake.gate.arm("write")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("media-disk-fake-\(UUID())")
        let pipeline = MediaPipeline(cacheRoot: root, downloader: { _, _ in Data([33]) }, diskFactory: { _ in fake })
        pipeline.beginAccount()
        let write = Task { await pipeline.originalData(for: url) }
        await fake.gate.waitUntilEntered()
        pipeline.endAccount()
        #expect(pipeline.sessionID == nil)
        fake.gate.open()
        #expect(await write.value == nil)
        await pipeline.waitForDiskOperations()
        #expect(fake.snapshot.0.isEmpty)
        #expect(fake.snapshot.1 == ["write", "purge"])
    }
}

extension MediaDiskConcurrencyTests {
    @Test func cancelledConsumerDoesNotExecuteQueuedWrite() async {
        let fake = GatedFakeMediaDisk()
        let gate = MediaDiskGate()
        gate.arm("write")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("media-disk-cancel-\(UUID())")
        let pipeline = MediaPipeline(cacheRoot: root, downloader: { _, _ in Data([44]) }, diskOperation: gate.operation, diskFactory: { _ in fake })
        pipeline.beginAccount()
        let work = Task { await pipeline.originalData(for: url) }
        await gate.waitUntilEntered()
        work.cancel()
        gate.open()
        #expect(await work.value == nil)
        await pipeline.waitForDiskOperations()
        #expect(fake.snapshot.0.isEmpty)
        #expect(fake.snapshot.1.isEmpty)
        pipeline.endAccount()
        await pipeline.waitForDiskOperations()
    }
}
