import Foundation
import Observation

/// An in-memory attachment. Its identifier remains stable until it is removed.
public struct StagedAttachment: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let filename: String
    public let data: Data

    public init(id: UUID = UUID(), filename: String, data: Data) {
        self.id = id
        self.filename = filename
        self.data = data
    }

    /// Discord hides an attachment behind a spoiler when its filename starts with this.
    public static let spoilerPrefix = "SPOILER_"
    /// The longest filename the upload route accepts.
    static let maximumFilenameBytes = 255

    public var isSpoiler: Bool { filename.hasPrefix(Self.spoilerPrefix) }

    /// The same file with the spoiler prefix added or removed. A name that would grow past the
    /// upload limit stays as it was.
    func settingSpoiler(_ on: Bool) -> StagedAttachment {
        guard on != isSpoiler else { return self }
        let name = on ? Self.spoilerPrefix + filename : String(filename.dropFirst(Self.spoilerPrefix.count))
        guard !name.isEmpty, name.utf8.count <= Self.maximumFilenameBytes else { return self }
        return StagedAttachment(id: id, filename: name, data: data)
    }
}

/// Owns a single composer's attachment draft. All state transitions occur on the main actor.
@MainActor @Observable
public final class AttachmentDraftStore {
    public static let maximumFiles = 10
    public static let maximumFileBytes = 8 * 1024 * 1024
    public static let maximumTotalBytes = 9 * 1024 * 1024

    public enum Failure: Error, Equatable, Sendable {
        case tooManyFiles, fileTooLarge, totalTooLarge, duplicate, invalidURL, unreadable
    }

    /// A loader must honor the supplied byte limit. The store also verifies its result.
    public typealias Loader = @Sendable (URL, Int) async throws -> Data

    public private(set) var channelID: String?
    public private(set) var attachments: [StagedAttachment] = []
    public private(set) var failure: Failure?
    public private(set) var isLoading = false
    public var totalBytes: Int { attachments.reduce(0) { $0 + $1.data.count } }

    @ObservationIgnored private let loader: Loader
    @ObservationIgnored private var sources: [UUID: URL] = [:]
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    public init(loader: @escaping Loader = AttachmentDraftStore.loadFile) { self.loader = loader }

    /// Switches ownership, discarding the previous draft and cancelling its pending work.
    public func selectChannel(_ channelID: String?) {
        guard self.channelID != channelID else { return }
        clear()
        self.channelID = channelID
    }

    /// Stages only these explicitly supplied URLs. A new call supersedes any pending call.
    /// Successfully loaded files remain staged if a later file in the batch fails.
    public func stage(_ urls: [URL]) async {
        guard channelID != nil else { return }
        invalidatePending()
        failure = nil
        let token = generation
        isLoading = true
        let task = Task { [weak self] in
            guard let self else { return }
            await self.load(urls, generation: token)
        }
        loadTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if generation == token {
            loadTask = nil
            isLoading = false
        }
    }

    public func remove(id: UUID) {
        // Pending work may include the same source; invalidate it before releasing the value.
        invalidatePending()
        attachments.removeAll { $0.id == id }
        sources[id] = nil
        failure = nil
    }

    /// Records a staging failure that happens before the store itself is involved
    /// (for example a pasted picture that could not be written to its temporary file).
    public func reportFailure(_ failure: Failure) { self.failure = failure }

    /// Marks or unmarks one staged file as a spoiler. The prefix only changes the outgoing
    /// name; the source file on disk is untouched.
    public func setSpoiler(_ on: Bool, for id: UUID) {
        guard let index = attachments.firstIndex(where: { $0.id == id }) else { return }
        attachments[index] = attachments[index].settingSpoiler(on)
    }

    /// Releases staged bytes and invalidates all pending completions, including non-cooperative loaders.
    public func clear() {
        invalidatePending()
        attachments.removeAll()
        sources.removeAll()
        failure = nil
    }

    private func invalidatePending() {
        generation &+= 1
        loadTask?.cancel()
        loadTask = nil
        isLoading = false
    }

    private func load(_ urls: [URL], generation token: UInt64) async {
        for url in urls {
            guard token == generation, !Task.isCancelled else { return }
            guard url.isFileURL else { failure = .invalidURL; return }
            let source = url.standardizedFileURL
            guard !sources.values.contains(source) else { failure = .duplicate; return }
            guard attachments.count < Self.maximumFiles else { failure = .tooManyFiles; return }
            let remaining = Self.maximumTotalBytes - totalBytes
            let limit = min(Self.maximumFileBytes, remaining)
            do {
                let data = try await loader(url, limit)
                guard token == generation, !Task.isCancelled else { return }
                guard data.count <= Self.maximumFileBytes else { failure = .fileTooLarge; return }
                guard data.count <= remaining else { failure = .totalTooLarge; return }
                let item = StagedAttachment(filename: url.lastPathComponent, data: data)
                attachments.append(item)
                sources[item.id] = source
            } catch is CancellationError {
                return
            } catch let error as Failure {
                guard token == generation, !Task.isCancelled else { return }
                // The smaller remaining budget determines which limit was exceeded.
                failure = error == .fileTooLarge && remaining < Self.maximumFileBytes ? .totalTooLarge : error
                return
            } catch {
                guard token == generation, !Task.isCancelled else { return }
                failure = .unreadable
                return
            }
        }
    }

    /// Performs bounded reads away from the main actor, keeping the scope only while the handle is open.
    public nonisolated static func loadFile(_ url: URL, limit: Int) async throws -> Data {
        guard url.isFileURL, limit >= 0 else { throw Failure.invalidURL }
        let task = Task.detached(priority: .userInitiated) {
            try readFile(url, limit: limit, startAccess: { $0.startAccessingSecurityScopedResource() },
                         stopAccess: { $0.stopAccessingSecurityScopedResource() })
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
    }

    // Scope hooks make balancing observable without requiring a real security-scoped bookmark.
    nonisolated static func readFile(_ url: URL, limit: Int, startAccess: (URL) -> Bool,
                                     stopAccess: (URL) -> Void) throws -> Data {
        guard url.isFileURL, limit >= 0 else { throw Failure.invalidURL }
        try Task.checkCancellation()
        let scoped = startAccess(url)
        defer { if scoped { stopAccess(url) } }
        do {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw Failure.unreadable }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var result = Data()
            while true {
                try Task.checkCancellation()
                // Read one extra byte at the boundary to distinguish exact fit from overflow.
                let chunk = try handle.read(upToCount: min(64 * 1024, limit - result.count + 1)) ?? Data()
                if chunk.isEmpty { return result }
                guard chunk.count <= limit - result.count else { throw Failure.fileTooLarge }
                result.append(chunk)
            }
        } catch is CancellationError { throw CancellationError() }
        catch let error as Failure { throw error }
        catch { throw Failure.unreadable }
    }
}
