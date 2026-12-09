import Foundation

/// One speaker's audio for a single playout tick.
struct VoiceUserAudioFrame: Equatable, Sendable {
    var generation: UInt64
    var userId: Snowflake
    var samples: [Int16]
}

/// Sums per-speaker audio into one buffer, applying each speaker's local volume and mute.
struct VoiceMixer {
    /// Frames from another generation are dropped, as are speakers that are muted or at zero
    /// volume. The result is empty when nothing contributes, so a silent tick enqueues nothing.
    func mix(_ frames: [VoiceUserAudioFrame],
             generation: UInt64,
             settings: VoiceUserAudioSettings) -> [Int16] {
        let audible = frames.filter { frame in
            frame.generation == generation
                && !settings.isMuted(frame.userId)
                && settings.volume(for: frame.userId) > 0
        }
        guard let length = audible.map(\.samples.count).max(), length > 0 else { return [] }
        var mixed = [Int32](repeating: 0, count: length)
        for frame in audible {
            let volume = settings.volume(for: frame.userId)
            for (index, sample) in frame.samples.enumerated() {
                mixed[index] += Int32((Double(sample) * volume).rounded())
            }
        }
        // Boosted or simultaneous voices can exceed full scale; limit softly instead of clipping.
        return VoiceLimiter.limit(mixed)
    }
}
