import AppKit
import Foundation

/// Decides whether a captured buffer is forwarded, given the input mode and key state.
public struct PushToTalkGate: Equatable, Sendable {
    public var mode: VoiceInputMode
    public var held: Bool

    public init(mode: VoiceInputMode = .voiceActivity, held: Bool = false) {
        self.mode = mode
        self.held = held
    }

    /// Voice activity always forwards; push to talk forwards only while the key is held.
    public var forwards: Bool { mode == .voiceActivity || held }

    /// Drops capture regardless of mode, used when a call ends.
    public static let closed = PushToTalkGate(mode: .pushToTalk, held: false)
}

/// The key a stored push-to-talk name refers to.
enum PushToTalkKey: Equatable, Sendable {
    case modifier(NSEvent.ModifierFlags)
    case character(String)
    case unrecognized

    /// Maps a stored name to the modifier or single character it names. Anything else is
    /// unrecognised, which keeps the gate closed.
    static func named(_ name: String) -> PushToTalkKey {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed.lowercased() {
        case "control": return .modifier(.control)
        case "option": return .modifier(.option)
        case "command": return .modifier(.command)
        case "shift": return .modifier(.shift)
        default:
            guard trimmed.count == 1 else { return .unrecognized }
            return .character(trimmed.lowercased())
        }
    }

    var isModifier: Bool {
        if case .modifier = self { return true }
        return false
    }
}

/// Watches the configured key while a call is live. Global events need accessibility trust;
/// without it only in-app key events are observed.
@MainActor final class PushToTalkKeyMonitor {
    private var global: Any?
    private var local: Any?
    private var key: PushToTalkKey = .unrecognized
    private var onChange: ((Bool) -> Void)?

    /// Installs both monitors. Returns a note when only in-app key events can be observed.
    @discardableResult
    func start(key name: String, onChange: @escaping (Bool) -> Void) -> String? {
        stop()
        self.onChange = onChange
        let key = PushToTalkKey.named(name)
        self.key = key
        guard key != .unrecognized else {
            onChange(false)
            return "The push-to-talk key \"\(name)\" is not recognised. The microphone stays muted."
        }
        let mask: NSEvent.EventTypeMask = key.isModifier ? .flagsChanged : [.keyDown, .keyUp]
        global = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handle(event)
        }
        local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handle(event)
            return event
        }
        guard global != nil else {
            return "Push-to-talk only responds while PaneCord is in front. Allow accessibility access to use it everywhere."
        }
        return nil
    }

    func stop() {
        if let global { NSEvent.removeMonitor(global) }
        if let local { NSEvent.removeMonitor(local) }
        global = nil
        local = nil
        onChange = nil
        key = .unrecognized
    }

    private func handle(_ event: NSEvent) {
        switch key {
        case .modifier(let flag):
            onChange?(event.modifierFlags.contains(flag))
        case .character(let character):
            guard event.type == .keyDown || event.type == .keyUp,
                  event.charactersIgnoringModifiers?.lowercased() == character else { return }
            onChange?(event.type == .keyDown)
        case .unrecognized:
            onChange?(false)
        }
    }
}
