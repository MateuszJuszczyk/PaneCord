import AVFoundation
import Foundation

/// Reads a message body out loud with the system voice.
///
/// Discord speaks a `/tts` message once, when it arrives, and stops the previous one so
/// two messages never talk over each other. The synthesizer is created lazily: a session
/// that never receives a spoken message never touches the speech service.
@MainActor
public final class SpeechSynthesizer {
    public static let shared = SpeechSynthesizer()

    private var synthesizer: AVSpeechSynthesizer?

    init() {}

    /// Whether a voice is currently reading.
    public var isSpeaking: Bool { synthesizer?.isSpeaking ?? false }

    /// Reads one body, replacing whatever was being read.
    public func speak(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let voice = synthesizer ?? AVSpeechSynthesizer()
        synthesizer = voice
        if voice.isSpeaking { voice.stopSpeaking(at: .immediate) }
        voice.speak(AVSpeechUtterance(string: trimmed))
    }

    /// Stops the current reading, if any.
    public func stop() {
        synthesizer?.stopSpeaking(at: .immediate)
    }
}

/// The seam between the model and the voice, so a test can assert what would be spoken
/// without starting the speech service.
@MainActor
public struct SpeechDelivery {
    public var speak: (String) -> Void
    public var stop: () -> Void

    public init(speak: @escaping (String) -> Void, stop: @escaping () -> Void) {
        self.speak = speak
        self.stop = stop
    }

    public static let live = SpeechDelivery(
        speak: { SpeechSynthesizer.shared.speak($0) },
        stop: { SpeechSynthesizer.shared.stop() }
    )
}
