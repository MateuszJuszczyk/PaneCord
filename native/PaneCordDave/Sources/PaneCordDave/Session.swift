import Foundation
import CDave

public enum DaveError: Error, Equatable {
    case creationFailed, invalidVersion, invalidUserID, invalidGroupID
    case notInitialized, missingKeyPackage, invalidInput, operationFailed, notReady
}

private final class FailureFlag {
    private let lock = NSLock()
    private var value = false
    func clear() { lock.lock(); value = false; lock.unlock() }
    func set() { lock.lock(); value = true; lock.unlock() }
    func failed() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
}

/// A serialized owner of a libdave session. An initialized session is not an MLS group.
public final class DaveSession {
    private static let suppressUpstreamLogs: Void = { daveSetLogSinkCallback { _, _, _, _ in } }()
    private let lock = NSLock()
    private let failure = FailureFlag()
    private var handle: DAVESessionHandle
    private var initialized = false
    private var participants = Set<String>()
    private static let maxMessage = 1_048_576

    public static var maximumProtocolVersion: UInt16 { daveMaxSupportedProtocolVersion() }

    public init() throws {
        _ = Self.suppressUpstreamLogs
        let flag = failure
        guard let handle = daveSessionCreate(nil, nil, { _, _, context in
            guard let context else { return }
            Unmanaged<FailureFlag>.fromOpaque(context).takeUnretainedValue().set()
        }, Unmanaged.passUnretained(flag).toOpaque()) else { throw DaveError.creationFailed }
        self.handle = handle
    }
    deinit { daveSessionDestroy(handle) }

    public var protocolVersion: UInt16 {
        lock.lock(); defer { lock.unlock() }
        return daveSessionGetProtocolVersion(handle)
    }
    private static func validate(_ id: String) throws {
        guard let n = UInt64(id), n > 0, String(n) == id else { throw DaveError.invalidUserID }
    }
    private func checkMessage(_ data: Data) throws {
        guard !data.isEmpty && data.count <= Self.maxMessage else { throw DaveError.invalidInput }
    }
    private func requireInitialized() throws {
        if !initialized { throw DaveError.notInitialized }
        if failure.failed() { throw DaveError.operationFailed }
    }
    private func checkFailure() throws { if failure.failed() { throw DaveError.operationFailed } }

    public func initialize(version: UInt16, groupID: UInt64, userID: String) throws {
        guard version > 0 && version <= Self.maximumProtocolVersion else { throw DaveError.invalidVersion }
        guard groupID > 0 else { throw DaveError.invalidGroupID }
        try Self.validate(userID)
        lock.lock(); defer { lock.unlock() }
        clearParticipants()
        initialized = false
        // Reset upstream retains its external sender, so start each initialization
        // with a fresh session and its own signaling identity.
        guard let replacement = daveSessionCreate(nil, nil, { _, _, context in
            guard let context else { return }
            Unmanaged<FailureFlag>.fromOpaque(context).takeUnretainedValue().set()
        }, Unmanaged.passUnretained(failure).toOpaque()) else { throw DaveError.creationFailed }
        daveSessionDestroy(handle)
        handle = replacement
        failure.clear()
        userID.withCString { daveSessionInit(handle, version, groupID, $0) }
        try checkFailure()
        // Init returns void. A usable key package is the observable initialization check,
        // not evidence that an MLS group or media keys exist.
        var bytes: UnsafeMutablePointer<UInt8>?
        var count = 0
        daveSessionGetMarshalledKeyPackage(handle, &bytes, &count)
        defer { daveFree(bytes) }
        try checkFailure()
        guard bytes != nil, count > 0, count <= Self.maxMessage else { throw DaveError.missingKeyPackage }
        initialized = true
    }
    private func clearParticipants() {
        for id in participants { id.withCString { daveSessionRemoveRecognizedUser(handle, $0) } }
        participants.removeAll()
    }
    public func reset() {
        lock.lock(); defer { lock.unlock() }
        clearParticipants()
        daveSessionReset(handle)
        initialized = false
    }
    public func addRecognizedUser(_ id: String) throws {
        try Self.validate(id)
        lock.lock(); defer { lock.unlock() }
        try requireInitialized()
        id.withCString { daveSessionAddRecognizedUser(handle, $0) }
        participants.insert(id)
    }
    public func removeRecognizedUser(_ id: String) throws {
        try Self.validate(id)
        lock.lock(); defer { lock.unlock() }
        try requireInitialized()
        id.withCString { daveSessionRemoveRecognizedUser(handle, $0) }
        participants.remove(id)
    }
    public func setExternalSender(_ data: Data) throws {
        try checkMessage(data)
        lock.lock(); defer { lock.unlock() }
        try requireInitialized()
        data.withUnsafeBytes { daveSessionSetExternalSender(handle, $0.bindMemory(to: UInt8.self).baseAddress, data.count) }
        try checkFailure()
    }
    public func marshalledKeyPackage() throws -> Data {
        lock.lock(); defer { lock.unlock() }
        try requireInitialized()
        var bytes: UnsafeMutablePointer<UInt8>?
        var count = 0
        daveSessionGetMarshalledKeyPackage(handle, &bytes, &count)
        defer { daveFree(bytes) }
        try checkFailure()
        guard let bytes, count > 0, count <= Self.maxMessage else { throw DaveError.missingKeyPackage }
        return Data(bytes: bytes, count: count)
    }
    public func processProposals(_ data: Data) throws -> Data {
        try checkMessage(data)
        lock.lock(); defer { lock.unlock() }
        try requireInitialized()
        var bytes: UnsafeMutablePointer<UInt8>?
        var count = 0
        data.withUnsafeBytes { daveSessionProcessProposals(handle, $0.bindMemory(to: UInt8.self).baseAddress, data.count, &bytes, &count) }
        defer { daveFree(bytes) }
        try checkFailure()
        guard let bytes, count > 0, count <= Self.maxMessage else { throw DaveError.operationFailed }
        return Data(bytes: bytes, count: count)
    }
    public enum CommitOutcome: Equatable { case ignored, applied([UInt64]) }
    public func processCommit(_ data: Data) throws -> CommitOutcome {
        try checkMessage(data)
        lock.lock(); defer { lock.unlock() }
        try requireInitialized()
        guard let result = data.withUnsafeBytes({ daveSessionProcessCommit(handle, $0.bindMemory(to: UInt8.self).baseAddress, data.count) }) else { throw DaveError.operationFailed }
        defer { daveCommitResultDestroy(result) }
        try checkFailure()
        guard !daveCommitResultIsFailed(result) else { throw DaveError.operationFailed }
        if daveCommitResultIsIgnored(result) { return .ignored }
        var ids: UnsafeMutablePointer<UInt64>?
        var count = 0
        daveCommitResultGetRosterMemberIds(result, &ids, &count)
        defer { daveFree(ids) }
        guard count >= 0, count <= 4096, count == 0 || ids != nil else { throw DaveError.operationFailed }
        return .applied(ids.map { Array(UnsafeBufferPointer(start: $0, count: count)) } ?? [])
    }
    public func processWelcome(_ data: Data) throws -> [UInt64] {
        try checkMessage(data)
        lock.lock(); defer { lock.unlock() }
        try requireInitialized()
        guard let result = data.withUnsafeBytes({ daveSessionProcessWelcome(handle, $0.bindMemory(to: UInt8.self).baseAddress, data.count) }) else { throw DaveError.operationFailed }
        defer { daveWelcomeResultDestroy(result) }
        try checkFailure()
        var ids: UnsafeMutablePointer<UInt64>?
        var count = 0
        daveWelcomeResultGetRosterMemberIds(result, &ids, &count)
        defer { daveFree(ids) }
        guard count >= 0, count <= 4096, count == 0 || ids != nil else { throw DaveError.operationFailed }
        return ids.map { Array(UnsafeBufferPointer(start: $0, count: count)) } ?? []
    }
}
