import AppKit
import Foundation
import Testing
@testable import PaneCordKit

/// Serves synthetic responses for `https://pool.test/...` without touching the network.
final class PoolTestProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var payload = Data(repeating: 7, count: 4_096)
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "pool.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        if url.path == "/hang" { return }
        let status = url.path == "/missing" ? 404 : 200
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/2", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if status == 200 { client?.urlProtocol(self, didLoad: Self.payload) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite struct PooledDownloadTests {
    let allowAll: @Sendable (URL) -> Bool = { $0.host == "pool.test" }

    private func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PoolTestProtocol.self]
        return configuration
    }

    @Test func reusesOneSessionAcrossRequests() async throws {
        let pool = BoundedMediaDownload()
        defer { pool.invalidate() }
        let configuration = configuration()
        let first = pool.currentSession(for: configuration)
        guard case .data(let a) = await pool.fetch(URL(string: "https://pool.test/a")!, limit: 1 << 20, configuration: configuration, allowsURL: allowAll),
              case .data(let b) = await pool.fetch(URL(string: "https://pool.test/b")!, limit: 1 << 20, configuration: configuration, allowsURL: allowAll)
        else { Issue.record("downloads failed"); return }
        #expect(a.count == 4_096 && b.count == 4_096)
        #expect(pool.currentSession(for: configuration) === first)
        #expect(pool.activeTransferCount == 0)
    }

    @Test func enforcesByteLimitAndStatusAndPolicy() async {
        let pool = BoundedMediaDownload()
        defer { pool.invalidate() }
        let configuration = configuration()
        if case .data = await pool.fetch(URL(string: "https://pool.test/big")!, limit: 1_000, configuration: configuration, allowsURL: allowAll) {
            Issue.record("over-limit body was accepted")
        }
        guard case .expired = await pool.fetch(URL(string: "https://pool.test/missing")!, limit: 1 << 20, configuration: configuration, allowsURL: allowAll) else {
            Issue.record("404 should report expiry"); return
        }
        guard case .failed = await pool.fetch(URL(string: "https://other.test/x")!, limit: 1 << 20, configuration: configuration, allowsURL: allowAll) else {
            Issue.record("disallowed URL was fetched"); return
        }
    }

    @Test func cancellationFinishesOnlyThatTransfer() async throws {
        let pool = BoundedMediaDownload()
        defer { pool.invalidate() }
        let configuration = configuration()
        let hanging = Task { await pool.fetch(URL(string: "https://pool.test/hang")!, limit: 1 << 20, configuration: configuration, allowsURL: allowAll) }
        for _ in 0..<1_000 where pool.activeTransferCount == 0 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(pool.activeTransferCount == 1)
        guard case .data = await pool.fetch(URL(string: "https://pool.test/ok")!, limit: 1 << 20, configuration: configuration, allowsURL: allowAll) else {
            Issue.record("sibling transfer failed"); return
        }
        hanging.cancel()
        guard case .failed = await hanging.value else { Issue.record("cancelled transfer returned data"); return }
        for _ in 0..<1_000 where pool.activeTransferCount != 0 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(pool.activeTransferCount == 0)
    }
}

@Suite struct MediaRequestKeyTests {
    @Test func bucketsSharePixelSizesAndPrecomputeExpiry() {
        let url = URL(string: "https://cdn.discordapp.com/attachments/1/2/a.png?ex=7fffffff&is=1&hm=2")!
        let small = MediaRequest(url: url, maxPixel: 48, animated: false)
        let medium = MediaRequest(url: url, maxPixel: 64, animated: false)
        #expect(small.key == medium.key)
        #expect(small.maxPixel == 64)
        #expect(MediaRequest(url: url, maxPixel: 80, animated: false).maxPixel == 128)
        #expect(MediaRequest(url: url, maxPixel: 1000, animated: false).maxPixel == 1024)
        #expect(small.expiry == MediaPipeline.expiry(url))
        #expect(!small.key.contains("hm="))
    }

    @Test func persistentNamespaceSurvivesRestartUntilLogout() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("panecord-ns-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let url = URL(string: "https://cdn.discordapp.com/avatars/1/a.png")!
        let bytes = try #require(MockMedia.data(for: MockMedia.url("image", "ns", ["w": "16", "h": "16"])))
        let pipeline = MediaPipeline(cacheRoot: root, downloader: { _, _ in bytes })
        pipeline.beginAccount(namespace: "abc123")
        #expect(await pipeline.originalData(for: url) != nil)
        await pipeline.waitForDiskOperations()
        pipeline.endAccount(clearDisk: false)
        await pipeline.waitForDiskOperations()
        let folder = root.appendingPathComponent("account-abc123")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).count == 1)
        pipeline.beginAccount(namespace: "abc123")
        pipeline.endAccount()
        await pipeline.waitForDiskOperations()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }
}

@Suite struct MediaCacheClearingTests {
    @Test func twemojiClearsAndRefills() {
        Twemoji.clearCache()
        #expect(Twemoji.image(for: "🔥") != nil)
        Twemoji.clearCache()
        let small = Twemoji.image(for: "🔥")
        #expect(small?.cgImage(forProposedRect: nil, context: nil, hints: nil)?.width ?? 0 <= 44)
    }

    @Test func gifPreviewCacheClears() throws {
        let url = URL(string: "https://media.tenor.com/clear-test.gif")!
        let context = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        GIFSearchPreviewLoader.store(DecodedImage(frames: [try #require(context.makeImage())], delays: [0]), for: url)
        #expect(GIFSearchPreviewLoader.cached(url) != nil)
        GIFSearchPreviewLoader.clear()
        #expect(GIFSearchPreviewLoader.cached(url) == nil)
    }
}

@MainActor @Suite struct MediaViewerCloseTests {
    @Test func closingReleasesContent() {
        let viewer = MediaViewer()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 50, height: 50), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSView()
        viewer.attach(window)
        window.close()
        #expect(window.contentView == nil)
        #expect(viewer.window == nil)
    }
}
