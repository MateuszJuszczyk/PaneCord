import Foundation
import PaneCordAudio

/// Owns one encoder and one DAVE sender for the session generation in which it was created.
public final class VoiceSender {
    private let lock = NSLock()
    private let encoder: OpusEncoder
    private let media: DaveSession.OpusMedia

    fileprivate init(media: DaveSession.OpusMedia) throws {
        self.media = media
        self.encoder = try OpusEncoder()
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
        try VoiceSender(media: makeOpusMedia(userID: userID, ssrc: ssrc, sender: true, reserveVoiceSender: true))
    }

    public func voiceReceiver(userID: String) throws -> VoiceReceiver {
        try VoiceReceiver(media: opusReceiver(userID: userID))
    }
}
