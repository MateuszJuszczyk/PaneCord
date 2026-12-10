import Foundation
import PaneCordCore

/// Bounded transfers over shared, pooled URLSessions so HTTP/2 multiplexing and TLS resumption
/// survive between images. One session per configuration + proxy signature; a delegate routes
/// each task's callbacks to its own `Transfer`, which accumulates chunks under a hard cap.
final class BoundedMediaDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Result { case data(Data), expired, failed }

    /// One request's state. Every mutation happens under `lock`.
    private final class Transfer: @unchecked Sendable {
        let lock = NSLock()
        let limit: Int
        let allowsURL: @Sendable (URL) -> Bool
        var buffer = Data()
        var continuation: CheckedContinuation<Result, Never>?
        var task: URLSessionDataTask?
        var finished = false
        var responseAccepted = false
        init(limit: Int, allowsURL: @escaping @Sendable (URL) -> Bool) { self.limit = limit; self.allowsURL = allowsURL }

        func finish(_ result: Result) {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            let continuation = self.continuation
            self.continuation = nil
            let task = self.task
            self.task = nil
            buffer = Data()
            lock.unlock()
            task?.cancel()
            continuation?.resume(returning: result)
        }
    }

    private let lock = NSLock()
    private var transfers: [ObjectIdentifier: Transfer] = [:]
    private(set) var session: URLSession?
    private var signature: String?

    /// Pools keyed by the caller's configuration identity (media vs. GIF search differ in timeouts).
    private static let poolLock = NSLock()
    /// The configuration is retained with its pool so its identity is never reused.
    nonisolated(unsafe) private static var pools: [ObjectIdentifier: (URLSessionConfiguration, BoundedMediaDownload)] = [:]

    static func pool(for configuration: URLSessionConfiguration) -> BoundedMediaDownload {
        poolLock.withLock {
            let id = ObjectIdentifier(configuration)
            if let pool = pools[id] { return pool.1 }
            let pool = BoundedMediaDownload()
            pools[id] = (configuration, pool)
            return pool
        }
    }

    /// Limit and URL policy for tasks this pool did not start (and the pool's defaults).
    private let defaultLimit: Int
    private let defaultPolicy: @Sendable (URL) -> Bool

    init(limit: Int = 0, allowsURL: @escaping @Sendable (URL) -> Bool = MediaPipeline.allowed) {
        defaultLimit = limit
        defaultPolicy = allowsURL
    }

    var activeTransferCount: Int { lock.withLock { transfers.count } }

    static func fetch(_ url: URL, limit: Int, configuration: URLSessionConfiguration,
                      allowsURL: @escaping @Sendable (URL) -> Bool = MediaPipeline.allowed) async -> Result {
        await pool(for: configuration).fetch(url, limit: limit, configuration: configuration, allowsURL: allowsURL)
    }

    func fetch(_ url: URL, limit: Int, configuration: URLSessionConfiguration,
               allowsURL: @escaping @Sendable (URL) -> Bool = MediaPipeline.allowed) async -> Result {
        guard limit >= 0, allowsURL(url), !Task.isCancelled else { return .failed }
        let transfer = Transfer(limit: limit, allowsURL: allowsURL)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                start(url, transfer: transfer, configuration: configuration, continuation: continuation)
            }
        } onCancel: { transfer.finish(.failed) }
    }

    /// The live session for the current proxy, rebuilt only when the proxy changes.
    func currentSession(for configuration: URLSessionConfiguration) -> URLSession {
        lock.withLock { sessionLocked(for: configuration) }
    }

    /// Cancels everything in flight and breaks the session's retain on this delegate.
    func invalidate() {
        let session = lock.withLock { () -> URLSession? in
            let session = self.session
            self.session = nil
            signature = nil
            return session
        }
        session?.invalidateAndCancel()
    }

    private func sessionLocked(for configuration: URLSessionConfiguration) -> URLSession {
        // A copy: the caller's configuration is shared, and the proxy may change between loads.
        let routed = (configuration.copy() as? URLSessionConfiguration) ?? configuration
        NetworkProxy.current?.apply(to: routed)
        let key = Self.signature(routed.connectionProxyDictionary)
        if let session, signature == key { return session }
        // In-flight tasks on the old session finish normally; it is torn down after them.
        session?.finishTasksAndInvalidate()
        let fresh = URLSession(configuration: routed, delegate: self, delegateQueue: nil)
        session = fresh
        signature = key
        return fresh
    }

    private static func signature(_ proxy: [AnyHashable: Any]?) -> String {
        guard let proxy, !proxy.isEmpty else { return "" }
        return proxy.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ";")
    }

    private func start(_ url: URL, transfer: Transfer, configuration: URLSessionConfiguration,
                       continuation: CheckedContinuation<Result, Never>) {
        transfer.lock.lock()
        guard !transfer.finished else { transfer.lock.unlock(); continuation.resume(returning: .failed); return }
        transfer.continuation = continuation
        let task: URLSessionDataTask = lock.withLock {
            let task = sessionLocked(for: configuration).dataTask(with: url)
            transfers[ObjectIdentifier(task)] = transfer
            return task
        }
        transfer.task = task
        transfer.lock.unlock()
        task.resume()
    }

    private func transfer(_ task: URLSessionTask) -> Transfer? { lock.withLock { transfers[ObjectIdentifier(task)] } }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let transfer = transfer(task) else {
            completionHandler(request.url.map(defaultPolicy) == true ? request : nil)
            return
        }
        guard let url = request.url, transfer.allowsURL(url) else {
            completionHandler(nil)
            transfer.finish(.failed)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let transfer = transfer(dataTask) else { completionHandler(.cancel); return }
        guard let http = response as? HTTPURLResponse, let url = http.url, transfer.allowsURL(url) else {
            completionHandler(.cancel); transfer.finish(.failed); return
        }
        if http.statusCode == 403 || http.statusCode == 404 {
            completionHandler(.cancel); transfer.finish(.expired); return
        }
        guard (200..<300).contains(http.statusCode), response.expectedContentLength <= Int64(transfer.limit) else {
            completionHandler(.cancel); transfer.finish(.failed); return
        }
        transfer.lock.lock()
        let allow = !transfer.finished
        if allow { transfer.responseAccepted = true }
        transfer.lock.unlock()
        completionHandler(allow ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let transfer = transfer(dataTask) else { return }
        transfer.lock.lock()
        guard !transfer.finished else { transfer.lock.unlock(); return }
        guard data.count <= transfer.limit - transfer.buffer.count else { transfer.lock.unlock(); transfer.finish(.failed); return }
        transfer.buffer.append(data)
        transfer.lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let transfer = lock.withLock({ transfers.removeValue(forKey: ObjectIdentifier(task)) }) else { return }
        transfer.lock.lock()
        let data = transfer.buffer
        let accepted = transfer.responseAccepted
        transfer.lock.unlock()
        transfer.finish(error == nil && accepted ? .data(data) : .failed)
    }

    func urlSession(_ session: URLSession, didBecomeInvalidWithError error: Error?) {
        lock.withLock { if self.session === session { self.session = nil; signature = nil } }
    }
}
