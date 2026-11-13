import Foundation
import CDave

public enum DaveError: Error, Equatable {
    case creationFailed
    case invalidVersion
    case invalidUserID
    case invalidGroupID
    case notInitialized
    case missingKeyPackage
}

/// Owns one libdave session. Calls are serialized, including destruction.
/// This lifecycle wrapper does not establish a group or encrypt media.
public final class DaveSession {
    // libdave logs key packages by default. The process-global sink must not be replaced.
    private static let suppressUpstreamLogs: Void = {
        daveSetLogSinkCallback { _, _, _, _ in }
    }()
    private let lock = NSLock()
    private let handle: DAVESessionHandle
    private var initialized = false

    public static var maximumProtocolVersion: UInt16 { daveMaxSupportedProtocolVersion() }

    public init() throws {
        _ = Self.suppressUpstreamLogs
        // No session callback is registered: no borrowed userData or callback lifetime escapes.
        guard let handle = daveSessionCreate(nil, nil, nil, nil) else { throw DaveError.creationFailed }
        self.handle = handle
    }

    deinit { daveSessionDestroy(handle) }

    public var protocolVersion: UInt16 {
        lock.lock(); defer { lock.unlock() }
        return daveSessionGetProtocolVersion(handle)
    }

    public func initialize(version: UInt16, groupID: UInt64, userID: String) throws {
        guard version > 0 && version <= Self.maximumProtocolVersion else { throw DaveError.invalidVersion }
        guard groupID > 0 else { throw DaveError.invalidGroupID }
        guard let numericID = UInt64(userID), numericID > 0, String(numericID) == userID else { throw DaveError.invalidUserID }
        lock.lock(); defer { lock.unlock() }
        userID.withCString { daveSessionInit(handle, version, groupID, $0) }
        initialized = true
    }

    public func reset() {
        lock.lock(); defer { lock.unlock() }
        daveSessionReset(handle)
        initialized = false
    }

    public func marshalledKeyPackage() throws -> Data {
        lock.lock(); defer { lock.unlock() }
        guard initialized else { throw DaveError.notInitialized }
        var bytes: UnsafeMutablePointer<UInt8>?
        var count = 0
        daveSessionGetMarshalledKeyPackage(handle, &bytes, &count)
        defer { daveFree(bytes) }
        guard let bytes, count > 0 else { throw DaveError.missingKeyPackage }
        return Data(bytes: bytes, count: count)
    }
}
