import Synchronization

/// Who can be heard in the call right now, taken from the audio itself. Discord announces a
/// speaker once, when they first talk, and never announces the account's own microphone, so
/// that message can neither end the speaking ring nor draw the own one.
final class VoiceSpeakingMeter: Sendable {
    /// Quieter audio counts as silence. Some clients keep sending a silent stream.
    static let audible = VoiceActivityDetector.automaticMinimum
    /// Bridges the pauses between words, so the ring does not flicker.
    static let hold: Duration = .milliseconds(300)

    private struct State {
        var heard: [Snowflake: ContinuousClock.Instant] = [:]
        /// What the last `speakers(at:)` returned.
        var shown: Set<Snowflake> = []
    }
    private let state = Mutex(State())

    /// Notes one frame. True when this user is not shown as speaking yet.
    func hear(_ user: Snowflake, _ samples: [Int16], at now: ContinuousClock.Instant = .now) -> Bool {
        guard VoiceActivityDetector.decibels(samples) >= Self.audible else { return false }
        return state.withLock { state in
            state.heard[user] = now
            return !state.shown.contains(user)
        }
    }

    func speakers(at now: ContinuousClock.Instant = .now) -> Set<Snowflake> {
        state.withLock { state in
            state.heard = state.heard.filter { $0.value.duration(to: now) < Self.hold }
            state.shown = Set(state.heard.keys)
            return state.shown
        }
    }

    func reset() { state.withLock { $0 = State() } }
}
