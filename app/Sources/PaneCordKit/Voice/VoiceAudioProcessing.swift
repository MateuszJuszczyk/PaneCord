import Foundation
import Synchronization

/// Noise suppression strength. Apple's voice processing offers one level.
public enum VoiceNoiseSuppression: String, CaseIterable, Identifiable, Codable, Sendable {
    case off, standard
    public var id: String { rawValue }
}

/// What the input/output voice processing unit does. macOS bundles echo cancellation and noise
/// suppression in one unit, so it is either on or bypassed; automatic gain control is its own
/// switch inside it.
struct VoiceProcessingOptions: Equatable, Sendable {
    var enabled: Bool
    var automaticGainControl: Bool

    static let off = VoiceProcessingOptions(enabled: false, automaticGainControl: false)
}

/// The voice-activity gate settings the capture worker reads for every frame.
struct VoiceActivityConfiguration: Equatable, Sendable {
    var enabled: Bool
    var automatic: Bool
    /// dBFS, -100...0.
    var threshold: Double

    /// Forwards every frame: push to talk and tests that need raw capture.
    static let passThrough = VoiceActivityConfiguration(enabled: false, automatic: false, threshold: -100)
}

/// Decides per 20 ms frame whether speech is present. A frame above the threshold opens the gate
/// at once; it closes only after `hangoverFrames` quiet frames, so word endings are not clipped.
/// Automatic mode follows the room's noise floor and opens a fixed margin above it.
struct VoiceActivityDetector: Sendable {
    static let floorDecibels = -100.0
    /// 300 ms of trailing audio after the last loud frame.
    static let hangoverFrames = 15
    /// How far above the noise floor automatic mode opens.
    static let automaticMargin = 15.0
    /// Speech never opens the automatic gate below this level, so a silent room stays closed.
    static let automaticMinimum = -60.0

    private(set) var noiseFloor = -60.0
    private var quietFrames = Int.max
    private(set) var isOpen = false

    static func clampThreshold(_ value: Double) -> Double {
        guard value.isFinite else { return -50 }
        return min(max(value, floorDecibels), 0)
    }

    /// The RMS level of interleaved samples in dBFS, `floorDecibels` for silence.
    static func decibels(_ samples: [Int16]) -> Double {
        guard !samples.isEmpty else { return floorDecibels }
        var sum = 0.0
        for sample in samples {
            let value = Double(sample) / 32_768
            sum += value * value
        }
        let rms = (sum / Double(samples.count)).squareRoot()
        guard rms > 0 else { return floorDecibels }
        return max(floorDecibels, 20 * log10(rms))
    }

    /// The level automatic mode currently opens at.
    var automaticThreshold: Double { max(Self.automaticMinimum, noiseFloor + Self.automaticMargin) }

    /// Feeds one frame's level and returns whether the frame is transmitted.
    mutating func admit(level: Double, configuration: VoiceActivityConfiguration) -> Bool {
        guard configuration.enabled else { isOpen = true; return true }
        let threshold = configuration.automatic ? automaticThreshold : configuration.threshold
        // The floor drops quickly to a quieter room and climbs slowly, so speech cannot raise it
        // much before the hangover closes the gate.
        if level < noiseFloor {
            noiseFloor += (level - noiseFloor) * 0.5
        } else if !isOpen || level < threshold {
            noiseFloor = min(noiseFloor + 0.05, 0)
        }
        if level >= threshold {
            quietFrames = 0
        } else if quietFrames < Int.max {
            quietFrames += 1
        }
        isOpen = quietFrames <= Self.hangoverFrames
        return isOpen
    }
}

/// Keeps boosted or summed audio inside full scale without the harsh edge of hard clipping.
/// Below the knee the signal passes untouched.
enum VoiceLimiter {
    static let knee: Float = 0.8

    static func limit(_ value: Float) -> Float {
        guard value.isFinite else { return 0 }
        let magnitude = abs(value)
        guard magnitude > knee else { return value }
        let headroom = 1 - knee
        let compressed = knee + headroom * Float(tanh(Double((magnitude - knee) / headroom)))
        return value < 0 ? -compressed : compressed
    }

    /// Scales signed 16-bit samples by `gain` and limits the result.
    static func apply(gain: Double, to samples: inout [Int16]) {
        guard gain != 1 else { return }
        let factor = Float(max(0, gain))
        for index in samples.indices {
            let scaled = limit(Float(samples[index]) / 32_768 * factor)
            samples[index] = Int16(clamping: Int((scaled * 32_768).rounded()))
        }
    }

    /// Limits 32-bit sums of 16-bit samples, used where several speakers are mixed.
    static func limit(_ sums: [Int32]) -> [Int16] {
        sums.map { sum in
            let limited = limit(Float(sum) / 32_768)
            return Int16(clamping: Int((limited * 32_768).rounded()))
        }
    }
}

/// Software gain and the voice-activity gate on the capture worker. The main actor updates the
/// configuration; the worker reads it once per frame. The last frame's level is kept for meters.
final class VoiceInputConditioner: Sendable {
    private struct State {
        var gain = 1.0
        var activity = VoiceActivityConfiguration.passThrough
        var detector = VoiceActivityDetector()
        var level = VoiceActivityDetector.floorDecibels
        /// The loudest frame since the meter was last read.
        var peak = VoiceActivityDetector.floorDecibels
        var transmitting = false
        /// The newest frames the closed gate kept back, oldest first.
        var held: [[Int16]] = []
    }

    /// 60 ms sent ahead of the frame that opens the gate. Soft consonants start a word below the
    /// threshold and would otherwise be cut off.
    static let leadFrames = 3

    private let state = Mutex(State())

    func configure(gain: Double, activity: VoiceActivityConfiguration) {
        state.withLock {
            $0.gain = gain
            if $0.activity != activity {
                $0.detector = VoiceActivityDetector()
                $0.held.removeAll()
            }
            $0.activity = activity
        }
    }

    /// Applies gain and returns the frame when the gate admits it.
    func process(_ frame: [Int16]) -> [Int16]? { admit(frame).last }

    /// Drops frames held from before the capture gate closed. They must not be sent after an
    /// unmute.
    func forgetHeldFrames() { state.withLock { $0.held.removeAll() } }

    /// Applies gain and returns what to transmit now: nothing while the gate is closed, and the
    /// frames just before it when this frame opens it.
    func admit(_ frame: [Int16]) -> [[Int16]] {
        var samples = frame
        let gain = state.withLock { $0.gain }
        VoiceLimiter.apply(gain: gain, to: &samples)
        let level = VoiceActivityDetector.decibels(samples)
        return state.withLock { state in
            state.level = level
            state.peak = max(state.peak, level)
            state.transmitting = state.detector.admit(level: level, configuration: state.activity)
            guard state.transmitting else {
                if state.held.count == Self.leadFrames { state.held.removeFirst() }
                state.held.append(samples)
                return []
            }
            defer { state.held.removeAll() }
            return state.held + [samples]
        }
    }

    /// The loudest level in dBFS since the previous read, and whether the latest frame was
    /// transmitted. Reading resets the peak.
    func readMeter() -> (level: Double, transmitting: Bool) {
        state.withLock { state in
            defer { state.peak = VoiceActivityDetector.floorDecibels }
            return (state.peak, state.transmitting)
        }
    }

    /// Maps dBFS onto a 0...1 gauge covering -60...0 dB, where ordinary speech sits mid-scale.
    static func gauge(_ decibels: Double) -> Double {
        min(1, max(0, 1 + decibels / 60))
    }

    /// The level automatic mode opens at, for the settings meter.
    var automaticThreshold: Double { state.withLock { $0.detector.automaticThreshold } }
}
