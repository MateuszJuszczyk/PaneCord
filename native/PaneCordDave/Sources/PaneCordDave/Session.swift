import Foundation
import CDave

public enum DaveError: Error, Equatable {
    case creationFailed, invalidVersion, invalidUserID, invalidGroupID
    case notInitialized, missingKeyPackage, invalidInput, operationFailed, notReady
    /// This session generation already produced its one voice sender (or a
    /// sender attempt failed past the point of clean retry). Start a new
    /// session generation before creating another sender; cryptographic
    /// state is never reused across the failed attempt.
    case voiceSenderAlreadyReserved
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
    private var generation: UInt64 = 0
    private var voiceSenderGeneration: UInt64?
    private var roster = Set<UInt64>()
    private var localUserID: String?
    private var rosterValid = false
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
        generation &+= 1
        roster.removeAll(); rosterValid = false
        clearParticipants()
        initialized = false
        localUserID = nil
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
        localUserID = userID
        initialized = true
    }
    private func clearParticipants() {
        for id in participants { id.withCString { daveSessionRemoveRecognizedUser(handle, $0) } }
        participants.removeAll()
    }
    public func reset() {
        lock.lock(); defer { lock.unlock() }
        generation &+= 1
        roster.removeAll(); rosterValid = false
        clearParticipants()
        daveSessionReset(handle)
        localUserID = nil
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
        generation &+= 1
        roster.removeAll(); rosterValid = false
        id.withCString { daveSessionRemoveRecognizedUser(handle, $0) }
        participants.remove(id)
    }
    public func setExternalSender(_ data: Data) throws {
        try checkMessage(data)
        lock.lock(); defer { lock.unlock() }
        try requireInitialized()
        generation &+= 1
        roster.removeAll(); rosterValid = false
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
        generation &+= 1
        rosterValid = false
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
        generation &+= 1
        rosterValid = false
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
        let members = ids.map { Array(UnsafeBufferPointer(start: $0, count: count)) } ?? []
        for id in members {
            var signature: UnsafeMutablePointer<UInt8>?
            var length = 0
            daveCommitResultGetRosterMemberSignature(result, id, &signature, &length)
            defer { daveFree(signature) }
            guard length <= Self.maxMessage, length == 0 || signature != nil else { throw DaveError.operationFailed }
            if length == 0 { roster.remove(id) } else { roster.insert(id) }
        }
        rosterValid = true
        return .applied(Array(roster).sorted())
    }
    public func processWelcome(_ data: Data) throws -> [UInt64] {
        try checkMessage(data)
        lock.lock(); defer { lock.unlock() }
        try requireInitialized()
        generation &+= 1
        roster.removeAll(); rosterValid = false
        guard let result = data.withUnsafeBytes({ daveSessionProcessWelcome(handle, $0.bindMemory(to: UInt8.self).baseAddress, data.count) }) else { throw DaveError.operationFailed }
        defer { daveWelcomeResultDestroy(result) }
        try checkFailure()
        var ids: UnsafeMutablePointer<UInt64>?
        var count = 0
        daveWelcomeResultGetRosterMemberIds(result, &ids, &count)
        defer { daveFree(ids) }
        guard count >= 0, count <= 4096, count == 0 || ids != nil else { throw DaveError.operationFailed }
        let members = ids.map { Array(UnsafeBufferPointer(start: $0, count: count)) } ?? []
        roster = Set(members)
        rosterValid = true
        return members
    }
    /// Each media owner holds its own borrowed ratchet and keeps the session alive.
    final class OpusMedia {
        private let session: DaveSession
        private let generation: UInt64
        private let ratchet: DAVEKeyRatchetHandle
        private let encryptor: DAVEEncryptorHandle?
        private let decryptor: DAVEDecryptorHandle?
        private let ssrc: UInt32

        private let resources: MediaResources

        fileprivate init(resources: MediaResources, session: DaveSession, generation: UInt64, ratchet: DAVEKeyRatchetHandle,
                         encryptor: DAVEEncryptorHandle?, decryptor: DAVEDecryptorHandle?, ssrc: UInt32) {
            self.resources = resources
            self.session = session; self.generation = generation; self.ratchet = ratchet
            self.encryptor = encryptor; self.decryptor = decryptor; self.ssrc = ssrc
        }
        deinit {
            if let encryptor { resources.destroyEncryptor(encryptor) }
            if let decryptor { resources.destroyDecryptor(decryptor) }
            resources.destroyRatchet(ratchet)
        }
        /// Lock order: VoiceReceiver codec lock, then this session lock. Session
        /// signaling never acquires a receiver lock. Keep generation validation
        /// and decoder/PLC state mutation atomic with respect to reset/rekey.
        func withCurrentGeneration<T>(_ operation: () throws -> T) throws -> T {
            session.lock.lock(); defer { session.lock.unlock() }
            try session.requireInitialized()
            guard generation == session.generation else { throw DaveError.notReady }
            return try operation()
        }
        private func transform<T>(_ input: Data, encrypt: Bool, finish: (Data) throws -> T) throws -> T {
            guard !input.isEmpty && input.count <= DaveSession.maxMessage else { throw DaveError.invalidInput }
            return try withCurrentGeneration {
                let capacity: Int
                if encrypt, let encryptor { capacity = daveEncryptorGetMaxCiphertextByteSize(encryptor, DAVE_MEDIA_TYPE_AUDIO, input.count) }
                else if !encrypt, let decryptor { capacity = daveDecryptorGetMaxPlaintextByteSize(decryptor, DAVE_MEDIA_TYPE_AUDIO, input.count) }
                else { throw DaveError.invalidInput }
                guard capacity > 0 && capacity <= DaveSession.maxMessage + 1024 else { throw DaveError.operationFailed }
                var output = Data(count: capacity)
                var written = 0
                let success = input.withUnsafeBytes { source in
                    output.withUnsafeMutableBytes { destination in
                        if encrypt, let encryptor {
                            return daveEncryptorEncrypt(encryptor, DAVE_MEDIA_TYPE_AUDIO, ssrc,
                                source.bindMemory(to: UInt8.self).baseAddress, input.count,
                                destination.bindMemory(to: UInt8.self).baseAddress, capacity, &written) == DAVE_ENCRYPTOR_RESULT_CODE_SUCCESS
                        }
                        guard let decryptor else { return false }
                        return daveDecryptorDecrypt(decryptor, DAVE_MEDIA_TYPE_AUDIO,
                            source.bindMemory(to: UInt8.self).baseAddress, input.count,
                            destination.bindMemory(to: UInt8.self).baseAddress, capacity, &written) == DAVE_DECRYPTOR_RESULT_CODE_SUCCESS
                    }
                }
                try session.checkFailure()
                guard success && written > 0 && written <= capacity else { throw DaveError.operationFailed }
                output.count = written
                return try finish(output)
            }
        }
        func encrypt(_ frame: Data) throws -> Data { try transform(frame, encrypt: true, finish: { $0 }) }
        func decrypt(_ frame: Data) throws -> Data { try transform(frame, encrypt: false, finish: { $0 }) }
        func decrypt<T>(_ frame: Data, using operation: (Data) throws -> T) throws -> T {
            try transform(frame, encrypt: false, finish: operation)
        }
    }

    func opusSender(userID: String, ssrc: UInt32) throws -> OpusMedia {
        try makeOpusMedia(userID: userID, ssrc: ssrc, sender: true)
    }
    func opusReceiver(userID: String) throws -> OpusMedia {
        try makeOpusMedia(userID: userID, ssrc: 0, sender: false)
    }
    struct MediaResources {
        var ratchet = daveSessionGetKeyRatchet
        var encryptor = daveEncryptorCreate
        var decryptor = daveDecryptorCreate
        var destroyRatchet = daveKeyRatchetDestroy
        var destroyEncryptor = daveEncryptorDestroy
        var destroyDecryptor = daveDecryptorDestroy
    }

    func makeOpusMedia(userID: String, ssrc: UInt32, sender: Bool, reserveVoiceSender: Bool = false,
                       resources: MediaResources = MediaResources()) throws -> OpusMedia {
        try Self.validate(userID)
        guard !sender || ssrc != 0 else { throw DaveError.invalidInput }
        lock.lock(); defer { lock.unlock() }
        try requireInitialized()
        guard rosterValid, let id = UInt64(userID), roster.contains(id), !sender || localUserID == userID else { throw DaveError.notReady }
        if reserveVoiceSender {
            guard voiceSenderGeneration != generation else { throw DaveError.voiceSenderAlreadyReserved }
        }
        guard let ratchet = userID.withCString({ resources.ratchet(handle, $0) }) else { throw DaveError.notReady }
        if sender {
            guard let encryptor = resources.encryptor() else { resources.destroyRatchet(ratchet); throw DaveError.creationFailed }
            // Only a successfully created sender consumes the generation's
            // one reservation; a failed attempt above leaves a clean retry.
            if reserveVoiceSender { voiceSenderGeneration = generation }
            daveEncryptorSetPassthroughMode(encryptor, false)
            daveEncryptorAssignSsrcToCodec(encryptor, ssrc, DAVE_CODEC_OPUS)
            daveEncryptorSetKeyRatchet(encryptor, ratchet)
            return OpusMedia(resources: resources, session: self, generation: generation, ratchet: ratchet, encryptor: encryptor, decryptor: nil, ssrc: ssrc)
        }
        guard let decryptor = resources.decryptor() else { resources.destroyRatchet(ratchet); throw DaveError.creationFailed }
        daveDecryptorTransitionToKeyRatchet(decryptor, ratchet)
        return OpusMedia(resources: resources, session: self, generation: generation, ratchet: ratchet, encryptor: nil, decryptor: decryptor, ssrc: 0)
    }
}
