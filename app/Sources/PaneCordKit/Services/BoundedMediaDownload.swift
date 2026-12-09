import Foundation
import PaneCordCore

/// One owned session per transfer. Its delegate accumulates URLSession's chunks under a hard cap.
final class BoundedMediaDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Result { case data(Data), expired, failed }
    private let lock = NSLock()
    private let limit: Int
    private let allowsURL: @Sendable (URL) -> Bool
    private var buffer = Data()
    private var continuation: CheckedContinuation<Result, Never>?
    private var task: URLSessionDataTask?
    private var session: URLSession?
    private var finished = false
    private var responseAccepted = false

    init(limit: Int, allowsURL: @escaping @Sendable (URL) -> Bool = MediaPipeline.allowed) {
        self.limit = limit
        self.allowsURL = allowsURL
    }

    static func fetch(_ url: URL, limit: Int, configuration: URLSessionConfiguration,
                      allowsURL: @escaping @Sendable (URL) -> Bool = MediaPipeline.allowed) async -> Result {
        guard limit >= 0, allowsURL(url), !Task.isCancelled else { return .failed }
        let transfer = BoundedMediaDownload(limit: limit, allowsURL: allowsURL)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                transfer.start(url, configuration: configuration, continuation: continuation)
            }
        } onCancel: { transfer.finish(.failed) }
    }

    private func start(_ url: URL, configuration: URLSessionConfiguration, continuation: CheckedContinuation<Result, Never>) {
        lock.lock()
        guard !finished else { lock.unlock(); continuation.resume(returning: .failed); return }
        self.continuation = continuation
        // A copy: the caller's configuration is shared, and the proxy may change between loads.
        let routed = (configuration.copy() as? URLSessionConfiguration) ?? configuration
        NetworkProxy.current?.apply(to: routed)
        let session = URLSession(configuration: routed, delegate: self, delegateQueue: nil)
        let task = session.dataTask(with: url)
        self.session = session
        self.task = task
        task.resume()
        lock.unlock()
    }

    private func finish(_ result: Result) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        let task = self.task
        let session = self.session
        self.task = nil
        self.session = nil
        buffer = Data()
        lock.unlock()
        task?.cancel()
        session?.invalidateAndCancel()
        continuation?.resume(returning: result)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, allowsURL(url) else {
            completionHandler(nil)
            finish(.failed)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, let url = http.url, allowsURL(url) else {
            completionHandler(.cancel); finish(.failed); return
        }
        if http.statusCode == 403 || http.statusCode == 404 {
            completionHandler(.cancel); finish(.expired); return
        }
        guard (200..<300).contains(http.statusCode), response.expectedContentLength <= Int64(limit) else {
            completionHandler(.cancel); finish(.failed); return
        }
        lock.lock()
        let allow = !finished
        if allow { responseAccepted = true }
        lock.unlock()
        completionHandler(allow ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        guard data.count <= limit - buffer.count else { lock.unlock(); finish(.failed); return }
        buffer.append(data)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let data = buffer
        let accepted = responseAccepted
        lock.unlock()
        finish(error == nil && accepted ? .data(data) : .failed)
    }
}
