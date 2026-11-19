import AppKit

/// The short system sound a delivered notification plays. No audio file ships with the
/// app: the name resolves against the system sound library.
@MainActor
public enum NotificationSound {
    /// The system sound used for a delivered notification.
    public static let name = "Ping"

    /// Plays the sound. Nothing plays outside a bundled app, which keeps test runs and
    /// command-line tools silent.
    public static func play() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        if let sound = NSSound(named: NSSound.Name(name)) {
            sound.play()
        } else {
            NSSound.beep()
        }
    }
}
