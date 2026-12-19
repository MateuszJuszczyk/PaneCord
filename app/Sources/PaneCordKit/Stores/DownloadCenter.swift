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
    public fileprivate(set) var filename: String
    public fileprivate(set) var destination: URL
    /// The signed media address. Kept only while the app runs, for Retry; never stored.
    public let source: URL?
    public var state: State
    public let date: Date
    fileprivate(set) var chosenByUser = false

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

    public static let shared = DownloadCenter(accountScoped: true)
    private var historyKey: String?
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
                accountScoped: Bool = false, transfer: @escaping Transfer = DownloadTransfer.fetch) {
        self.defaults = defaults
        self.folder = folder
        self.toasts = toasts
        self.transfer = transfer
        historyKey = accountScoped ? nil : Self.historyKey
        restoreHistory()
    }

    func activate(account: Snowflake?) {
        let key = account.map { Self.historyKey + "." + String($0) }
        guard key != historyKey || account == nil else { return }
        cancelAll()
        historyKey = key
        downloads.removeAll()
        restoreHistory()
    }

    func forget(account: Snowflake) {
        defaults.removeObject(forKey: Self.historyKey + "." + String(account))
    }

    private func restoreHistory() {
        guard let historyKey else { return }
        downloads = (defaults.array(forKey: historyKey) as? [[String: Any]] ?? []).compactMap { entry in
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
        start(source, destination: destination, chosenByUser: true)
    }

    public func cancel(_ id: Download.ID) {
        guard tasks[id] != nil else { return }
        tasks.removeValue(forKey: id)?.cancel()
        update(id) { $0.state = .cancelled }
    }

    public func cancelAll() {
        for id in Array(tasks.keys) { cancel(id) }
    }

    /// Never reuse a previous save panel's consent, even for the same path.
    public func retry(_ id: Download.ID, confirmedDestination: URL? = nil) {
        guard let download = downloads.first(where: { $0.id == id }), let source = download.source,
              download.state == .cancelled || download.state == .failed,
              download.chosenByUser == (confirmedDestination != nil) else { return }
        downloads.removeAll { $0.id == id }
        start(source, destination: confirmedDestination ?? download.destination, chosenByUser: download.chosenByUser)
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

    /// A save-panel confirmation applies to the selected file as it was at selection.
    private struct FileStamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let seconds: Int
        let nanos: Int

        init?(_ url: URL) {
            var info = stat()
            guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
            device = info.st_dev
            inode = info.st_ino
            seconds = info.st_ctimespec.tv_sec
            nanos = info.st_ctimespec.tv_nsec
        }
    }

    @discardableResult
    private func start(_ source: URL, destination: URL, chosenByUser: Bool = false) -> UUID {
        let replacing = chosenByUser ? FileStamp(destination) : nil
        let id = UUID()
        downloads.insert(Download(id: id, filename: destination.lastPathComponent, destination: destination,
                                  source: source, state: .running(received: 0, total: nil), date: Date(), chosenByUser: chosenByUser), at: 0)
        let transfer = transfer
        let report: @Sendable (Int64, Int64?) -> Void = { [weak self] received, total in
            guard let self else { return }
            Task { @MainActor in self.progressed(id, received: received, total: total) }
        }
        tasks[id] = Task { [weak self] in
            do {
                // Place partial bytes on the target volume. Publishing is then a rename,
                // including when the save panel points at an external drive.
                try Task.checkCancellation()
                let directory = try await Self.stagingDirectory(for: destination)
                defer { try? FileManager.default.removeItem(at: directory) }
                let staging = directory.appending(path: "app.panecord.download-\(id.uuidString)")
                try Task.checkCancellation()
                try await transfer(source, staging, report)
                try await Self.quarantine(staging)
                try Task.checkCancellation()
                var target = destination
                var suffix = 1
                while true {
                    do {
                        try Self.publish(staging, to: target, replacing: replacing)
                        break
                    } catch let error as CocoaError where error.code == .fileWriteFileExists && !chosenByUser {
                        suffix += 1
                        target = destination.deletingLastPathComponent().appending(path: Self.numbered(destination.lastPathComponent, suffix))
                    }
                }
                self?.update(id) {
                    $0.destination = target
                    $0.filename = target.lastPathComponent
                }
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
                        actionTitle: LocalizedString.string("downloads.showInFinder")) { [weak self] in
                guard let self, downloads.contains(where: { $0.id == id }) else { return }
                reveal(download)
            }
        } else {
            toasts.show(LocalizedString.string("downloads.failedToast", download.filename), kind: .error)
        }
    }

    private func update(_ id: UUID, _ change: (inout Download) -> Void) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        change(&downloads[index])
    }

    private func persist() {
        guard let historyKey else { return }
        let history = downloads.filter { $0.state == .finished }.prefix(Self.historyLimit)
        defaults.set(history.map { ["name": $0.filename, "path": $0.destination.path, "date": $0.date] as [String: Any] },
                     forKey: historyKey)
    }

    private func freeDestination(for name: String) -> URL {
        let taken = Set(downloads.filter(\.state.isRunning).map(\.destination.lastPathComponent))
        var candidate = name
        var number = 1
        while taken.contains(candidate) || FileManager.default.fileExists(atPath: folder.appending(path: candidate).path) {
            number += 1
            candidate = Self.numbered(name, number)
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
        return numbered(name, 1)
    }

    private nonisolated static func numbered(_ name: String, _ number: Int) -> String {
        let ext = (name as NSString).pathExtension
        let suffix = number == 1 ? "" : " \(number)"
        let ending = ext.isEmpty || ext.utf8.count > 180 ? "" : "." + ext
        let budget = 200 - suffix.utf8.count - ending.utf8.count
        var stem = ""
        for character in (name as NSString).deletingPathExtension {
            guard stem.utf8.count + character.utf8.count <= budget else { break }
            stem.append(character)
        }
        return (stem.isEmpty ? String("attachment".prefix(budget)) : stem) + suffix + ending
    }

    @concurrent private static func stagingDirectory(for destination: URL) async throws -> URL {
        try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                    appropriateFor: destination, create: true)
    }

    @concurrent private static func quarantine(_ staging: URL) async throws {
        try Task.checkCancellation()
        var file = staging
        var values = URLResourceValues()
        values.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String]
        try file.setResourceValues(values)
    }

    // Only the final same-volume commit is serialized with cancellation and account changes.
    private static func publish(_ staging: URL, to destination: URL, replacing: FileStamp?) throws {
        if let replacing {
            guard FileStamp(destination) == replacing else { throw CocoaError(.fileWriteFileExists) }
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: staging)
        } else {
            // Exclusive rename closes the race between choosing a name and publishing.
            guard renamex_np(staging.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
                let code = errno
                if code == EEXIST { throw CocoaError(.fileWriteFileExists) }
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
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
        private var completed: Result<Void, any Error>?
        private var moveFailure: (any Error)?
        private var reported: Int64 = 0

        init(staging: URL, progress: @escaping @Sendable (Int64, Int64?) -> Void) {
            self.staging = staging
            self.progress = progress
        }

        func begin(_ task: URLSessionDownloadTask, _ continuation: CheckedContinuation<Void, any Error>) {
            let earlyResult = lock.withLock { () -> Result<Void, any Error>? in
                if let completed { return completed }
                self.continuation = continuation
                return nil
            }
            if let earlyResult {
                continuation.resume(with: earlyResult)
            } else {
                task.resume()
            }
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
            let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
            let (continuation, outcome) = lock.withLock { () -> (CheckedContinuation<Void, any Error>?, Result<Void, any Error>) in
                let result: Result<Void, any Error>
                if let error = error ?? moveFailure { result = .failure(error) }
                else if !(200..<300).contains(status) { result = .failure(URLError(.badServerResponse)) }
                else { result = .success(()) }
                if let continuation = self.continuation {
                    self.continuation = nil
                    return (continuation, result)
                }
                completed = result
                return (nil, result)
            }
            continuation?.resume(with: outcome)
        }
    }
}
