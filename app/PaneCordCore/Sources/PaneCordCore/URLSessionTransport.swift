import Foundation

/// Native transport. HTTP statuses are passed through; retry policy belongs to Rust.
public final class URLSessionHttpTransport: HttpTransport, @unchecked Sendable {
    private let session: URLSession

    public init(session: URLSession? = nil) { self.session = session ?? privateSession() }

    public func send(request: HttpRequest) async throws -> HttpResponse {
        guard let url = URL(string: request.url) else {
            throw TransportError.Network(message: "Invalid HTTP URL")
        }
        var native = URLRequest(url: url)
        native.httpMethod = request.method
        native.httpBody = request.body
        if let timeout = request.timeoutMs { native.timeoutInterval = Double(timeout) / 1000 }
        for header in request.headers { native.addValue(header.value, forHTTPHeaderField: header.name) }
        do {
            let (data, response) = try await session.data(for: native)
            guard let response = response as? HTTPURLResponse else {
                throw TransportError.Network(message: "Expected HTTP response")
            }
            return HttpResponse(status: UInt16(response.statusCode), headers: response.allHeaderFields.map {
                HttpHeader(name: String(describing: $0.key), value: String(describing: $0.value))
            }, body: data)
        } catch { throw transportError(error) }
    }
}

public final class URLSessionWsTransport: WsTransport, @unchecked Sendable {
    private let session: URLSession

    public init(session: URLSession? = nil) { self.session = session ?? privateSession() }

    public func connect(url: String, headers: [HttpHeader], maxMessageBytes: UInt32) async throws -> WsConnectionHandle {
        guard let url = URL(string: url), ["ws", "wss"].contains(url.scheme?.lowercased() ?? "") else {
            throw TransportError.Network(message: "Invalid WebSocket URL")
        }
        var request = URLRequest(url: url)
        for header in headers { request.addValue(header.value, forHTTPHeaderField: header.name) }
        let task = session.webSocketTask(with: request)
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
        task.cancel(with: closeCode, reason: Data(reason.utf8.prefix(123)))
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

private func privateSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.httpCookieStorage = nil
    configuration.urlCredentialStorage = nil
    return URLSession(configuration: configuration)
}
