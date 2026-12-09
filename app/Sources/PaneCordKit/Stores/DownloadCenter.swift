import AppKit
import Foundation
import Observation
import PaneCordCore

/// One saved attachment: running, or the record of where it went.
public struct Download: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case running(received: Int64, total: Int64?)
        case finished
        case failed
        case cancelled

        public var isRunning: Bool { if case .running = self { true } else { false } }
    }

    public let id: UUID
    public let filename: String
    public let destination: URL
    /// The signed media address. Kept only while the app runs, for Retry; never stored.
    public let source: URL?
    public var state: State
    public let date: Date

    /// Done, from 0 to 1, when the size is known.
    public var fraction: Double? {
        guard case .running(let received, let total?) = state, total > 0 else { return nil }
        return min(1, Double(received) / Double(total))
    }
}

/// Saves attachments to disk with progress, and remembers where they went. A file appears at
/// its destination only once it is complete, marked as downloaded so Gatekeeper checks it.
@MainActor @Observable
public final class DownloadCenter {
    /// Writes the bytes of `source` into `staging`, reporting bytes received and expected.
    public typealias Transfer = @Sendable (_ source: URL, _ staging: URL,
                                           _ progress: @escaping @Sendable (Int64, Int64?) -> Void) async throws -> Void

    public static let shared = DownloadCenter()
    static let historyKey = "PaneCordDownloadHistory"
    static let historyLimit = 50

    /// Newest first.
    public private(set) var downloads: [Download] = []
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let toasts: ToastCenter
    @ObservationIgnored private let transfer: Transfer

    public init(defaults: UserDefaults = .standard,
                folder: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                    ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Downloads"),
                toasts: ToastCenter = .shared,
                transfer: @escaping Transfer = DownloadTransfer.fetch) {
        self.defaults = defaults
        self.folder = folder
        self.toasts = toasts
        self.transfer = transfer
        downloads = (defaults.array(forKey: Self.historyKey) as? [[String: Any]] ?? []).compactMap { entry in
            guard let name = entry["name"] as? String, let path = entry["path"] as? String,
                  let date = entry["date"] as? Date else { return nil }
            return Download(id: UUID(), filename: name, destination: URL(filePath: path), source: nil, state: .finished, date: date)
        }
    }

    /// The most recent download of this address, so an attachment can show its progress.
    public func latest(for source: URL) -> Download? { downloads.first { $0.source == source } }

    public var runningCount: Int { downloads.filter(\.state.isRunning).count }

    /// Saves into the Downloads folder under a name that overwrites nothing.
    @discardableResult
    public func save(_ source: URL, filename: String) -> UUID {
        if let running = latest(for: source), running.state.isRunning { return running.id }
        return start(source, destination: freeDestination(for: Self.safeName(filename)))
    }

    /// Saves to a place the person chose in a save panel, which already asked about replacing.
    @discardableResult
    public func save(_ source: URL, to destination: URL) -> UUID {
        start(source, destination: destination)
    }

    public func cancel(_ id: Download.ID) {
        guard tasks[id] != nil else { return }
        tasks.removeValue(forKey: id)?.cancel()
        update(id) { $0.state = .cancelled }
    }

    public func cancelAll() {
        for id in Array(tasks.keys) { cancel(id) }
    }

    public func retry(_ id: Download.ID) {
        guard let download = downloads.first(where: { $0.id == id }), let source = download.source,
              !download.state.isRunning else { return }
        downloads.removeAll { $0.id == id }
        start(source, destination: download.destination)
    }

    /// Takes a row off the list. The file itself is left alone.
    public func remove(_ id: Download.ID) {
        cancel(id)
        downloads.removeAll { $0.id == id }
        persist()
    }

    public func clearInactive() {
        downloads.removeAll { !$0.state.isRunning }
        persist()
    }

    public func reveal(_ download: Download) {
        if FileManager.default.fileExists(atPath: download.destination.path) {
            NSWorkspace.shared.activateFileViewerSelecting([download.destination])
        } else {
            toasts.show(LocalizedString.string("downloads.missing", download.filename), kind: .error)
        }
    }

    public func open(_ download: Download) {
        if !NSWorkspace.shared.open(download.destination) { reveal(download) }
    }

    /// Waits for one download, for tests.
    func wait(_ id: Download.ID) async { await tasks[id]?.value }

    @discardableResult
    private func start(_ source: URL, destination: URL) -> UUID {
        let id = UUID()
        downloads.insert(Download(id: id, filename: destination.lastPathComponent, destination: destination,
                                  source: source, state: .running(received: 0, total: nil), date: Date()), at: 0)
        let transfer = transfer
        let report: @Sendable (Int64, Int64?) -> Void = { [weak self] received, total in
            guard let self else { return }
            Task { @MainActor in self.progressed(id, received: received, total: total) }
        }
        tasks[id] = Task { [weak self] in
            let staging = FileManager.default.temporaryDirectory.appending(path: "app.panecord.download-\(id.uuidString)")
            defer { try? FileManager.default.removeItem(at: staging) }
            do {
                try await transfer(source, staging, report)
                try Task.checkCancellation()
                try Self.publish(staging, to: destination)
                self?.finish(id, succeeded: true)
            } catch {
                self?.finish(id, succeeded: false)
            }
        }
        return id
    }

    /// Late reports must not bring a finished or cancelled row back, or move it backwards.
    private func progressed(_ id: UUID, received: Int64, total: Int64?) {
        update(id) {
            if case .running(let before, _) = $0.state, received >= before {
                $0.state = .running(received: received, total: total)
            }
        }
    }

    private func finish(_ id: UUID, succeeded: Bool) {
        // A cancelled download already says so.
        guard tasks.removeValue(forKey: id) != nil else { return }
        update(id) { $0.state = succeeded ? .finished : .failed }
        guard let download = downloads.first(where: { $0.id == id }) else { return }
        if succeeded {
            persist()
            toasts.show(LocalizedString.string("downloads.done", download.filename), kind: .success,
                        actionTitle: LocalizedString.string("downloads.showInFinder")) { [weak self] in self?.reveal(download) }
        } else {
            toasts.show(LocalizedString.string("downloads.failedToast", download.filename), kind: .error)
        }
    }

    private func update(_ id: UUID, _ change: (inout Download) -> Void) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        change(&downloads[index])
    }

    private func persist() {
        let history = downloads.filter { $0.state == .finished }.prefix(Self.historyLimit)
        defaults.set(history.map { ["name": $0.filename, "path": $0.destination.path, "date": $0.date] as [String: Any] },
                     forKey: Self.historyKey)
    }

    private func freeDestination(for name: String) -> URL {
        let taken = Set(downloads.filter(\.state.isRunning).map(\.destination.lastPathComponent))
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = name
        var number = 1
        while taken.contains(candidate) || FileManager.default.fileExists(atPath: folder.appending(path: candidate).path) {
            number += 1
            candidate = ext.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)"
        }
        return folder.appending(path: candidate)
    }

    /// A sender chooses the filename, so it may only ever name a plain, visible file.
    nonisolated static func safeName(_ raw: String) -> String {
        var name = String(raw.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) && !$0.properties.isBidiControl
        }.map(Character.init))
        name = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespaces)
        while name.hasPrefix(".") { name.removeFirst() }
        guard !name.isEmpty else { return "attachment" }
        let ext = (name as NSString).pathExtension
        var stem = (name as NSString).deletingPathExtension
        while stem.utf8.count + ext.utf8.count > 200, !stem.isEmpty { stem.removeLast() }
        return ext.isEmpty ? stem : "\(stem).\(ext)"
    }

    nonisolated private static func publish(_ staging: URL, to destination: URL) throws {
        var file = staging
        var values = URLResourceValues()
        values.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String]
        try file.setResourceValues(values)
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: staging)
        } else {
            try FileManager.default.moveItem(at: staging, to: destination)
        }
    }
}

/// The network side of a download: streams to disk, follows redirects only between the
/// hosts media may come from, and uses the configured proxy.
public enum DownloadTransfer {
    @Sendable public static func fetch(_ source: URL, _ staging: URL,
                                       _ progress: @escaping @Sendable (Int64, Int64?) -> Void) async throws {
        guard MediaPipeline.allowed(source) else { throw URLError(.unsupportedURL) }
        if source.scheme == MediaPipeline.mockScheme {
            guard let data = MockMedia.data(for: source) else { throw URLError(.fileDoesNotExist) }
            try data.write(to: staging)
            return
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        NetworkProxy.current?.apply(to: configuration)
        let delegate = Delegate(staging: staging, progress: progress)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: source)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                delegate.begin(task, continuation)
            }
        } onCancel: { task.cancel() }
    }

    private final class Delegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let staging: URL
        private let progress: @Sendable (Int64, Int64?) -> Void
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, any Error>?
        private var moveFailure: (any Error)?
        private var reported: Int64 = 0

        init(staging: URL, progress: @escaping @Sendable (Int64, Int64?) -> Void) {
            self.staging = staging
            self.progress = progress
        }

        func begin(_ task: URLSessionDownloadTask, _ continuation: CheckedContinuation<Void, any Error>) {
            lock.withLock { self.continuation = continuation }
            task.resume()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(request.url.map(MediaPipeline.allowed) == true ? request : nil)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
            // About a hundred updates per file, not one per network packet.
            let step = max(64 * 1024, (total ?? 0) / 100)
            let due = lock.withLock {
                guard totalBytesWritten - reported >= step || totalBytesWritten == total else { return false }
                reported = totalBytesWritten
                return true
            }
            if due { progress(totalBytesWritten, total) }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            // The temporary file is gone as soon as this returns.
            do { try FileManager.default.moveItem(at: location, to: staging) }
            catch { lock.withLock { moveFailure = error } }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            let (continuation, failure) = lock.withLock { () -> (CheckedContinuation<Void, any Error>?, (any Error)?) in
                defer { self.continuation = nil }
                return (self.continuation, moveFailure)
            }
            let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
            if let error = error ?? failure { continuation?.resume(throwing: error) }
            else if !(200..<300).contains(status) { continuation?.resume(throwing: URLError(.badServerResponse)) }
            else { continuation?.resume() }
        }
    }
}
