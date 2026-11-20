import Foundation

/// Clock form of a voice call's elapsed time. The shape is fixed by the digits, so it needs
/// no translation: `m:ss` under an hour, `h:mm:ss` above it.
enum VoiceCallDuration {
    /// The longest a call can read before the clock stops growing. A start time in the past
    /// by more than this is a broken payload, not a four-day call.
    static let maximum: TimeInterval = 99 * 3600 + 59 * 60 + 59

    /// Seconds elapsed since `start`, clamped to `0...maximum`. A start time in the future
    /// reads as zero rather than a negative clock.
    static func elapsed(since start: Date, now: Date) -> TimeInterval {
        min(max(now.timeIntervalSince(start), 0), maximum)
    }

    /// The clock for a number of seconds. Fractions are dropped, not rounded, so the clock
    /// never shows a second that has not finished.
    static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(min(max(seconds, 0), maximum))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let remainder = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remainder)
        }
        return String(format: "%d:%02d", minutes, remainder)
    }

    /// The clock for a call that started at `start`, read at `now`.
    static func clock(since start: Date, now: Date) -> String {
        clock(elapsed(since: start, now: now))
    }
}
