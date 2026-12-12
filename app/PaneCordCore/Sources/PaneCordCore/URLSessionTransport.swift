import Foundation

// UniFFI omits these conformances for a record containing a callback handle.
// Request equality continues to describe the wire request.
extension HttpRequest: Hashable {
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.method == rhs.method && lhs.url == rhs.url && lhs.headers == rhs.headers
            && lhs.body == rhs.body && lhs.timeoutMs == rhs.timeoutMs && lhs.responseLimit == rhs.responseLimit
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(method)
        hasher.combine(url)
        hasher.combine(headers)
        hasher.combine(body)
        hasher.combine(timeoutMs)
        hasher.combine(responseLimit)
    }
}

/// Native transport. HTTP statuses are passed through; retry policy belongs to Rust.
public final class URLSessionHttpTransport: HttpTransport, @unchecked Sendable {
    /// Upper bound for one collected response body, enforced while reading (the
    /// data task collects unbounded). The same budget the Rust transports enforce.
    public static let maxBodyBytes = 64 * 1024 * 1024

    private let session: URLSession?

    public init(session: URLSession? = nil, proxy: NetworkProxy? = NetworkProxy.current) {
        self.session = session ?? privateSession(proxy: proxy)
    }

    public func send(request: HttpRequest) async throws -> HttpResponse {
        let bodyLimit = min(Self.maxBodyBytes, request.responseLimit.map(Int.init) ?? Self.maxBodyBytes)
        guard let session else { throw TransportError.Network(message: "Invalid proxy") }
        guard let url = URL(string: request.url), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            throw TransportError.Network(message: "Invalid HTTP URL")
        }
        var native = URLRequest(url: url)
        native.httpMethod = request.method
        if let timeout = request.timeoutMs { native.timeoutInterval = Double(timeout) / 1000 }
        for header in request.headers { native.addValue(header.value, forHTTPHeaderField: header.name) }
        do {
            native.httpBody = request.body
            let delegate = TransportTaskDelegate(request.uploadProgress)
            // Read the response separately from its bytes, including empty 204s.
            // An upload response is subject to the same budget as a GET.
            let (bytes, response) = try await session.bytes(for: native, delegate: delegate)
            var data = Data()
            for try await byte in bytes {
                guard data.count < bodyLimit else {
                    bytes.task.cancel()
                    throw TransportError.TooLarge
                }
                data.append(byte)
            }
            guard let response = response as? HTTPURLResponse else {
                throw TransportError.Network(message: "Expected HTTP response")
            }
            return HttpResponse(status: UInt16(response.statusCode), headers: response.allHeaderFields.map {
                HttpHeader(name: String(describing: $0.key), value: String(describing: $0.value))
            }, body: data)
        } catch { throw transportError(error) }
    }
}

private final class TransportTaskDelegate: NSObject, URLSessionTaskDelegate {
    let progress: UploadBodyProgress?
    init(_ progress: UploadBodyProgress? = nil) { self.progress = progress }

    // Match Chromium. A redirect must never replay caller headers or upload data.
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard bytesSent > 0, totalBytesSent >= 0 else { return }
        progress?.report(sent: UInt64(totalBytesSent))
    }
}

public final class URLSessionWsTransport: WsTransport, @unchecked Sendable {
    /// A WebSocket close reason fits 123 UTF-8 bytes. Cutting at 123 bytes can split
    /// a multi-byte scalar, so the reason is shortened scalar by scalar instead.
    public static func closeReasonData(_ reason: String) -> Data {
        var data = Data()
        for scalar in reason.unicodeScalars {
            let piece = String(scalar).utf8
            if data.count + piece.count > 123 { break }
            data.append(contentsOf: piece)
        }
        return data
    }

    private let session: URLSession?

    public init(session: URLSession? = nil, proxy: NetworkProxy? = NetworkProxy.current) {
        self.session = session ?? privateSession(proxy: proxy)
    }

    public func connect(url: String, headers: [HttpHeader], maxMessageBytes: UInt32) async throws -> WsConnectionHandle {
        guard let session else { throw TransportError.Network(message: "Invalid proxy") }
        guard !Task.isCancelled else { throw TransportError.Cancelled }
        guard let url = URL(string: url), ["ws", "wss"].contains(url.scheme?.lowercased() ?? "") else {
            throw TransportError.Network(message: "Invalid WebSocket URL")
        }
        var request = URLRequest(url: url)
        for header in headers { request.addValue(header.value, forHTTPHeaderField: header.name) }
        let task = session.webSocketTask(with: request)
        task.delegate = TransportTaskDelegate()
        task.maximumMessageSize = Int(maxMessageBytes)
        task.resume()
        return WsConnectionHandle(connection: URLSessionWsConnection(task: task))
    }
}

private final class URLSessionWsConnection: WsConnection, @unchecked Sendable {
    private let task: URLSessionWebSocketTask
    private let lock = NSLock()
    private var closed = false

    init(task: URLSessionWebSocketTask) { self.task = task }
    deinit { task.cancel() }

    func receive() async throws -> WsFrame {
        do {
            switch try await task.receive() {
            case .string(let text): return .text(text: text)
            case .data(let data): return .binary(data: data)
            @unknown default: throw TransportError.Network(message: "Unknown WebSocket frame")
            }
        } catch { throw mapped(error) }
    }

    func send(frame: WsFrame) async throws {
        do {
            switch frame {
            case .text(let text): try await task.send(.string(text))
            case .binary(let data): try await task.send(.data(data))
            }
        } catch { throw mapped(error) }
    }

    func close(code: UInt16, reason: String) {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        let closeCode = URLSessionWebSocketTask.CloseCode(rawValue: Int(code)) ?? .goingAway
        task.cancel(with: closeCode, reason: URLSessionWsTransport.closeReasonData(reason))
    }

    private func mapped(_ error: Error) -> TransportError {
        if task.closeCode != .invalid {
            return .Closed(code: UInt16(task.closeCode.rawValue), reason: task.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? "")
        }
        if (error as NSError).code == URLError.dataLengthExceedsMaximum.rawValue {
            return .TooLarge
        }
        return transportError(error)
    }
}

private func transportError(_ error: Error) -> TransportError {
    if let error = error as? TransportError { return error }
    if error is CancellationError { return .Cancelled }
    if let error = error as? URLError {
        switch error.code {
        case .cancelled: return .Cancelled
        case .timedOut: return .Timeout
        default: break
        }
    }
    return .Network(message: error.localizedDescription)
}

private func privateSession(proxy: NetworkProxy?) -> URLSession? {
    guard proxy?.isValid != false else { return nil }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.httpCookieStorage = nil
    configuration.urlCredentialStorage = nil
    proxy?.apply(to: configuration)
    return URLSession(configuration: configuration)
}
