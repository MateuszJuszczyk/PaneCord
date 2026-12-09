import AppKit
import Observation
import SwiftUI

/// Captures the next key, key combination, modifier set or extra mouse button while recording.
/// A local monitor swallows the events, so a recorded ⌘Q does not quit the app.
@MainActor @Observable final class PushToTalkShortcutRecorderSession {
    private(set) var isRecording = false
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var recording = PushToTalkRecording()

    func start(onRecord: @escaping (PushToTalkShortcut) -> Void) {
        stop()
        isRecording = true
        recording = PushToTalkRecording()
        let mask: NSEvent.EventTypeMask = [.keyDown, .keyUp, .flagsChanged, .otherMouseDown, .otherMouseUp]
        monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self, let input = PushToTalkInput(event) else { return event }
            switch self.recording.feed(input, characters: event.charactersIgnoringModifiers) {
            case .pending: break
            case .cancelled: self.stop()
            case .recorded(let shortcut):
                self.stop()
                onRecord(shortcut)
            }
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        isRecording = false
    }

    isolated deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
}

/// The push-to-talk rows: the recorded shortcut, the release delay and, when global key
/// monitoring needs it, the Accessibility explanation.
struct PushToTalkSettingsRows: View {
    @Binding var settings: VoiceDeviceSettings
    @State private var recorder = PushToTalkShortcutRecorderSession()
    @State private var trusted = PushToTalkAccess.isTrusted

    var body: some View {
        LabeledContent(LocalizedString.string("settings.voice.pushToTalkKey")) {
            HStack(spacing: 8) {
                Text(recorder.isRecording
                     ? LocalizedString.string("settings.voice.ptt.recording")
                     : settings.pushToTalkShortcut?.label ?? LocalizedString.string("settings.voice.ptt.none"))
                    .foregroundStyle(recorder.isRecording ? .secondary : .primary)
                    .monospaced(!recorder.isRecording)
                Button(LocalizedString.string(recorder.isRecording ? "common.cancel" : "settings.voice.ptt.record")) {
                    if recorder.isRecording {
                        recorder.stop()
                    } else {
                        recorder.start { settings.pushToTalkShortcut = $0 }
                    }
                }
            }
        }
        LabeledContent(LocalizedString.string("settings.voice.ptt.releaseDelay")) {
            HStack(spacing: 8) {
                Slider(value: $settings.pushToTalkReleaseDelay, in: 0...VoiceDeviceSettings.maximumReleaseDelay)
                Text(LocalizedString.string("settings.voice.ptt.milliseconds",
                                            Int((settings.pushToTalkReleaseDelay * 1000).rounded())))
                    .monospacedDigit().frame(width: 64, alignment: .trailing)
            }
        }
        Text(LocalizedString.string("settings.voice.ptt.hint"))
            .font(.caption).foregroundStyle(.secondary)
        if settings.pushToTalkShortcut?.needsAccessibility != false, !trusted {
            VStack(alignment: .leading, spacing: 6) {
                Text(LocalizedString.string("settings.voice.ptt.accessibility"))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(LocalizedString.string("settings.voice.ptt.allowAccessibility")) {
                    PushToTalkAccess.request()
                }
            }
        }
        EmptyView()
            .onDisappear { recorder.stop() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                trusted = PushToTalkAccess.isTrusted
            }
    }
}
