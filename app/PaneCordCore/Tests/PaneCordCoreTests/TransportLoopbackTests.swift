import Foundation
import Network
import Synchronization
import Testing
@testable import PaneCordCore

private final class HTTPProbe: Sendable {
    private let listener: NWListener
    private let requests = Mutex<[String]>([])
    var received: [String] { requests.withLock { $0 } }
    var url: String { "http://127.0.0.1:\(listener.port!.rawValue)/" }

    // The tiny test requests use a fixed Content-Length. Wait for the whole
    // body before replying: a 307 on the first TCP segment can cancel a PUT
    // before URLSession even gets to send its body.
    private func read(_ connection: NWConnection, prefix: Data = Data(),
                      reply: Data, stall: Bool) {
        guard prefix.count < 8192 else { connection.cancel(); return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192 - prefix.count) { part, _, _, _ in
            guard let part, !part.isEmpty else { connection.cancel(); return }
            let request = prefix + part
            guard let separator = request.range(of: Data("\r\n\r\n".utf8)) else {
                self.read(connection, prefix: request, reply: reply, stall: stall)
                return
            }
            let length = String(decoding: request[..<separator.lowerBound], as: UTF8.self)
                .components(separatedBy: "\r\n")
                .first { $0.lowercased().hasPrefix("content-length:") }
                .flatMap { Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) } ?? 0
            guard request.count - separator.upperBound >= length else {
                self.read(connection, prefix: request, reply: reply, stall: stall)
                return
            }
            self.requests.withLock { $0.append(String(decoding: request, as: UTF8.self)) }
            connection.send(content: reply, completion: .contentProcessed { _ in
                if stall {
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in connection.cancel() }
                } else { connection.cancel() }
            })
        }
    }

    init(reply: String, body: Data = Data(), stall: Bool = false) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "transport-loopback")
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            connection.start(queue: queue)
            self.read(connection, reply: Data(reply.utf8) + body, stall: stall)
        }
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready: listener?.stateUpdateHandler = nil; ready.resume()
                case .failed(let error): listener?.stateUpdateHandler = nil; ready.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    deinit { listener.cancel() }
}

private final class ProgressProbe: UploadBodyProgress, @unchecked Sendable {
    let count = Mutex<UInt64>(0)
    override func report(sent: UInt64) { count.withLock { $0 = sent } }
}

@Test func nativeRedirectDoesNotReplayRequests() async throws {
    let target = try await HTTPProbe(reply: "HTTP/1.1 204 No Content\r\n\r\n")
    let source = try await HTTPProbe(reply: "HTTP/1.1 307 Temporary Redirect\r\nLocation: \(target.url)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
    let transport = URLSessionHttpTransport(proxy: nil)
    let progress = ProgressProbe(noHandle: .init())
    for upload in [false, true] {
        let request = HttpRequest(method: upload ? "PUT" : "GET", url: source.url,
                                  headers: [HttpHeader(name: "X-Private", value: "fixture")],
                                  body: upload ? Data([1, 2]) : nil, timeoutMs: 2000,
                                  uploadProgress: upload ? progress : nil)
        let result = try await transport.send(request: request)
        #expect(result.status == 307)
    }
    #expect(source.received.count == 2)
    #expect(source.received.last?.utf8.suffix(2).elementsEqual([1, 2]) == true)
    #expect(progress.count.withLock { $0 } == 2)
    #expect(target.received.isEmpty)
}

@Test func nativeCancellationDuringResponse() async throws {
    let source = try await HTTPProbe(reply: "HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\npartial", stall: true)
    let request = HttpRequest(method: "GET", url: source.url, headers: [], body: nil, timeoutMs: 3000)
    let task = Task { try await URLSessionHttpTransport(proxy: nil).send(request: request) }
    for _ in 0..<100 where source.received.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    #expect(!source.received.isEmpty)
    let start = ContinuousClock.now
    task.cancel()
    do { _ = try await task.value; Issue.record("Accepted incomplete body") }
    catch TransportError.Cancelled {}
    #expect(start.duration(to: .now) < .seconds(1))
}

@Test func invalidManualRouteFailsBeforeOpeningATask() async throws {
    let source = try await HTTPProbe(reply: "HTTP/1.1 204 No Content\r\n\r\n")
    let route = NetworkProxy(kind: .http, host: "", port: 8080)
    do {
        _ = try await URLSessionHttpTransport(proxy: route).send(request: HttpRequest(
            method: "GET", url: source.url, headers: [], body: nil, timeoutMs: 2000))
        Issue.record("Invalid proxy used the system route")
    } catch TransportError.Network {}
    do {
        _ = try await URLSessionWsTransport(proxy: route).connect(
            url: source.url.replacingOccurrences(of: "http:", with: "ws:"), headers: [], maxMessageBytes: 32)
        Issue.record("Invalid proxy started a WebSocket")
    } catch TransportError.Network {}
    #expect(source.received.isEmpty)
}

@Test func nativeChunkedResponseEnforcesLimitForUploadsAndReads() async throws {
    let source = try await HTTPProbe(reply: "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n2\r\nab\r\n1\r\nc\r\n0\r\n\r\n")
    let transport = URLSessionHttpTransport(proxy: nil)
    for upload in [false, true] {
        var request = HttpRequest(method: upload ? "PUT" : "GET", url: source.url, headers: [],
                                  body: upload ? Data([1]) : nil, timeoutMs: 2000)
        request.responseLimit = 3
        let result = try await transport.send(request: request)
        #expect(result.body == Data("abc".utf8))
        do {
            request.responseLimit = 2
            _ = try await transport.send(request: request)
            Issue.record("Accepted a byte beyond the limit")
        } catch TransportError.TooLarge {}
    }
}

@Test func nativeBudgetCountsDecompressedBytes() async throws {
    // gzip of 256 "x" bytes.
    let gzip = Data([31, 139, 8, 0, 0, 0, 0, 0, 2, 255, 171, 168, 24, 217, 0, 0, 16, 26, 238, 115, 0, 1, 0, 0])
    let source = try await HTTPProbe(
        reply: "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: \(gzip.count)\r\nConnection: close\r\n\r\n",
        body: gzip)
    var request = HttpRequest(method: "GET", url: source.url, headers: [], body: nil, timeoutMs: 2000)
    let transport = URLSessionHttpTransport(proxy: nil)
    request.responseLimit = 256
    let result = try await transport.send(request: request)
    #expect(result.body == Data(repeating: 120, count: 256))
    do {
        request.responseLimit = 255
        _ = try await transport.send(request: request)
        Issue.record("Accepted oversized decompressed response")
    } catch TransportError.TooLarge {}
}

@Test func nativeWebSocketRedirectDoesNotReachSecondListener() async throws {
    let target = try await HTTPProbe(reply: "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n\r\n")
    let destination = target.url.replacingOccurrences(of: "http:", with: "ws:")
    let source = try await HTTPProbe(reply: "HTTP/1.1 307 Temporary Redirect\r\nLocation: \(destination)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    let handle = try await URLSessionWsTransport(session: session).connect(
        url: source.url.replacingOccurrences(of: "http:", with: "ws:"),
        headers: [HttpHeader(name: "X-Private", value: "fixture")], maxMessageBytes: 32)
    defer { withExtendedLifetime(handle) {} }
    for _ in 0..<200 {
        if await session.allTasks.isEmpty { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await session.allTasks.isEmpty)
    #expect(!source.received.isEmpty)
    #expect(target.received.isEmpty)
}
