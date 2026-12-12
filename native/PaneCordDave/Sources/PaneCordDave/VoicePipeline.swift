import Foundation
import PaneCordAudio

/// Owns one encoder and one DAVE sender for the session generation in which it was created.
public final class VoiceSender {
    private let lock = NSLock()
    private let encoder: OpusEncoder
    private let media: DaveSession.OpusMedia

    fileprivate init(media: DaveSession.OpusMedia, encoder: OpusEncoder) {
        self.media = media
        self.encoder = encoder
    }

    /// Encodes exactly 960 interleaved stereo frames at 48 kHz and protects the Opus packet.
    public func encode(_ pcm: [Float]) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        return try media.encrypt(Data(encoder.encode(pcm)))
    }
}

/// Owns one decoder and one DAVE receiver for a particular authenticated sender.
public final class VoiceReceiver {
    private let lock = NSLock()
    private let decoder: OpusDecoder
    private let media: DaveSession.OpusMedia

    fileprivate init(media: DaveSession.OpusMedia) throws {
        self.media = media
        self.decoder = try OpusDecoder()
    }

    fileprivate func withCurrentGeneration<T>(_ operation: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        return try media.withCurrentGeneration(operation)
    }

    public func decode(_ ciphertext: Data) throws -> [Float] {
        lock.lock(); defer { lock.unlock() }
        return try media.decrypt(ciphertext) { try decoder.decode(Array($0)) }
    }
    /// Conceal a 20 ms loss only while this native DAVE generation remains valid.
    /// The caller must additionally gate on Control readiness and authenticate SSRC.
    public func concealLoss() throws -> [Float] {
        lock.lock(); defer { lock.unlock() }
        return try media.withCurrentGeneration { try decoder.concealLoss() }
    }
}

extension DaveSession {
    public func voiceSender(userID: String, ssrc: UInt32) throws -> VoiceSender {
        try voiceSender(userID: userID, ssrc: ssrc, makeEncoder: { try OpusEncoder() })
    }

    func voiceSender(userID: String, ssrc: UInt32, makeEncoder: () throws -> OpusEncoder) throws -> VoiceSender {
        // A codec failure must leave the session untouched. Once the media
        // reservation succeeds, constructing the sender cannot fail.
        let encoder = try makeEncoder()
        let media = try makeOpusMedia(userID: userID, ssrc: ssrc, sender: true, reserveVoiceSender: true)
        return VoiceSender(media: media, encoder: encoder)
    }

    public func voiceReceiver(userID: String) throws -> VoiceReceiver {
        try VoiceReceiver(media: opusReceiver(userID: userID))
    }
}

/// Serialized selector and decoder for one authenticated SSRC and DAVE generation.
public final class VoiceStreamAdapter {
    public enum InsertResult: Equatable {
        case accepted, duplicate, tooOld, tooFar, capacity, staleEpoch, invalidPayload, wrongSSRC
    }
    public enum Playout {
        case wait
        case pcm(sequence: UInt16, samples: [Float], concealed: Bool)
    }
    private let lock = NSLock()
    private let receiver: VoiceReceiver
    private let epoch: UInt64
    private let ssrc: UInt32
    private var buffer: VoiceJitterBuffer

    public init(epoch: UInt64, expectedSSRC: UInt32, receiver: VoiceReceiver,
                maxPackets: Int, maxBytes: Int, reorderWindow: UInt16, initialDelay: UInt64) {
        self.epoch = epoch; self.ssrc = expectedSSRC; self.receiver = receiver
        self.buffer = VoiceJitterBuffer(epoch: epoch, maxPackets: maxPackets, maxBytes: maxBytes,
                                        reorderWindow: reorderWindow, initialDelay: initialDelay)
    }

    /// Payload and SSRC must already be authenticated by the transport owner.
    public func insert(epoch: UInt64, ssrc: UInt32, sequence: UInt16,
                       authenticatedPayload: Data, tick: UInt64) throws -> InsertResult {
        lock.lock(); defer { lock.unlock() }
        return try receiver.withCurrentGeneration {
            guard epoch == self.epoch else { return .staleEpoch }
            guard ssrc == self.ssrc else { return .wrongSSRC }
            guard authenticatedPayload.count <= buffer.maxBytes else { return .capacity }
            switch buffer.insert(epoch: epoch, sequence: sequence, payload: Array(authenticatedPayload), tick: tick) {
            case .accepted: return .accepted
            case .duplicate: return .duplicate
            case .tooOld: return .tooOld
            case .tooFar: return .tooFar
            case .capacity: return .capacity
            case .staleEpoch: return .staleEpoch
            case .invalidPayload: return .invalidPayload
            }
        }
    }

    public func playout(epoch: UInt64, tick: UInt64) throws -> Playout {
        lock.lock(); defer { lock.unlock() }
        let selected = try receiver.withCurrentGeneration { () throws -> VoiceJitterBuffer.Playout in
            guard epoch == self.epoch else { throw DaveError.notReady }
            return buffer.playout(tick: tick)
        }
        switch selected {
        case .wait: return .wait
        case .packet(let sequence, let payload):
            return .pcm(sequence: sequence, samples: try receiver.decode(Data(payload)), concealed: false)
        case .loss(let sequence):
            return .pcm(sequence: sequence, samples: try receiver.concealLoss(), concealed: true)
        }
    }
}
