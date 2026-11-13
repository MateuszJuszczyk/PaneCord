import Foundation
import Testing
@testable import PaneCordKit

private final class StreamingProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (StreamingProtocol) -> Void)?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.handler?(self) }
    override func stopLoading() {}
    func respond(status: Int = 200, length: Int? = nil, chunks: [Data] = []) {
        let headers = length.map { ["Content-Length": String($0)] } ?? [:]
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in chunks { client?.urlProtocol(self, didLoad: chunk) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct MediaStreamingTests {
    let url = URL(string: "https://cdn.discordapp.com/attachments/1/2/file")!
    func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StreamingProtocol.self]
        return config
    }
    @Test func chunksAndLimits() async {
        StreamingProtocol.handler = { $0.respond(chunks: [Data([1, 2]), Data([3, 4])]) }
        if case .data(let bytes) = await BoundedMediaDownload.fetch(url, limit: 4, configuration: configuration()) {
            #expect(bytes == Data([1, 2, 3, 4]))
        } else { Issue.record("expected complete data") }
        if case .failed = await BoundedMediaDownload.fetch(url, limit: 3, configuration: configuration()) {} else { Issue.record("overflow accepted") }
        StreamingProtocol.handler = { $0.respond(length: 5) }
        if case .failed = await BoundedMediaDownload.fetch(url, limit: 4, configuration: configuration()) {} else { Issue.record("oversized length accepted") }
    }
    @Test func expiredAndWrongFinalHost() async {
        StreamingProtocol.handler = { $0.respond(status: 403) }
        if case .expired = await BoundedMediaDownload.fetch(url, limit: 4, configuration: configuration()) {} else { Issue.record("expiry lost") }
        StreamingProtocol.handler = { proto in
            let response = HTTPURLResponse(url: URL(string: "https://example.com/file")!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            proto.client?.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
            proto.client?.urlProtocolDidFinishLoading(proto)
        }
        if case .failed = await BoundedMediaDownload.fetch(url, limit: 4, configuration: configuration()) {} else { Issue.record("wrong host accepted") }
    }
    @Test func cancellationCompletes() async {
        let (started, signal) = AsyncStream<Void>.makeStream()
        StreamingProtocol.handler = { _ in signal.yield(()) }
        let task = Task { await BoundedMediaDownload.fetch(url, limit: 4, configuration: configuration()) }
        var iterator = started.makeAsyncIterator()
        await iterator.next()
        task.cancel()
        if case .failed = await task.value {} else { Issue.record("cancelled transfer succeeded") }
    }
    @Test func redirectDelegateChecksTargetBeforeFollowing() {
        let session = URLSession(configuration: configuration())
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: url) // Never resumed: delegate policy only.
        let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: nil)!
        for target in ["https://example.com/file", "file:///tmp/file", "https://user:pass@cdn.discordapp.com/file"] {
            let transfer = BoundedMediaDownload(limit: 4)
            transfer.urlSession(session, task: task, willPerformHTTPRedirection: response,
                                newRequest: URLRequest(url: URL(string: target)!)) { request in
                #expect(request == nil)
            }
        }
        let transfer = BoundedMediaDownload(limit: 4)
        let allowed = URL(string: "https://media.discordapp.net/attachments/1/2/file")!
        transfer.urlSession(session, task: task, willPerformHTTPRedirection: response,
                            newRequest: URLRequest(url: allowed)) { request in
            #expect(request?.url == allowed)
        }
    }

}
