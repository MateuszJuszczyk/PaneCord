import AppKit
import ApplicationServices
import Carbon.HIToolbox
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

/// One input event, reduced to what the shortcut cares about. Mirrors `NSEvent` so matching can
/// be tested without synthesizing events.
enum PushToTalkInput: Equatable, Sendable {
    case keyDown(code: UInt16, modifiers: UInt)
    case keyUp(code: UInt16)
    case modifiersChanged(UInt)
    /// `NSEvent.buttonNumber`: 2 is the middle button (mouse 3), 3 and 4 the side buttons.
    case mouseDown(button: Int, modifiers: UInt)
    case mouseUp(button: Int)

    init?(_ event: NSEvent) {
        let modifiers = PushToTalkShortcut.relevant(event.modifierFlags)
        switch event.type {
        case .keyDown:
            guard !event.isARepeat else { return nil }
            self = .keyDown(code: event.keyCode, modifiers: modifiers)
        case .keyUp: self = .keyUp(code: event.keyCode)
        case .flagsChanged: self = .modifiersChanged(modifiers)
        case .otherMouseDown: self = .mouseDown(button: event.buttonNumber, modifiers: modifiers)
        case .otherMouseUp: self = .mouseUp(button: event.buttonNumber)
        default: return nil
        }
    }
}

/// A recorded push-to-talk trigger: a key with optional modifiers, modifiers alone, or mouse
/// button 3, 4 or 5 with optional modifiers.
public struct PushToTalkShortcut: Codable, Equatable, Sendable {
    public var keyCode: UInt16?
    public var mouseButton: Int?
    /// Raw `NSEvent.ModifierFlags`, limited to command, option, control, shift and function.
    public var modifiers: UInt
    /// What the recorder showed, e.g. "⌥F" or "Mouse 4".
    public var label: String

    static let modifierMask: NSEvent.ModifierFlags = [.command, .option, .control, .shift, .function]
    static func relevant(_ flags: NSEvent.ModifierFlags) -> UInt {
        flags.intersection(modifierMask).rawValue
    }

    /// The default: hold Control.
    public static let control = PushToTalkShortcut(keyCode: nil, mouseButton: nil,
                                                   modifiers: NSEvent.ModifierFlags.control.rawValue,
                                                   label: symbols(NSEvent.ModifierFlags.control.rawValue))

    /// Whether a global monitor needs Accessibility access to see this shortcut. Mouse buttons
    /// without modifiers are delivered without it.
    var needsAccessibility: Bool { mouseButton == nil || modifiers != 0 }

    /// Whether the shortcut is held after `input`, given whether it was held before.
    func held(after input: PushToTalkInput, wasHeld: Bool) -> Bool {
        let required = modifiers
        func satisfied(_ current: UInt) -> Bool { current & required == required }
        switch input {
        case .keyDown(let code, let current):
            guard let keyCode, code == keyCode else { return wasHeld }
            return satisfied(current)
        case .keyUp(let code):
            return code == keyCode ? false : wasHeld
        case .mouseDown(let button, let current):
            guard let mouseButton, button == mouseButton else { return wasHeld }
            return satisfied(current)
        case .mouseUp(let button):
            return button == mouseButton ? false : wasHeld
        case .modifiersChanged(let current):
            if keyCode == nil && mouseButton == nil {
                return required != 0 && satisfied(current)
            }
            // Letting go of a required modifier ends a key or button press.
            return wasHeld && satisfied(current)
        }
    }

    /// Migrates the free-text key names earlier versions stored. Unknown names return nil.
    static func legacy(_ name: String) -> PushToTalkShortcut? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let flags: NSEvent.ModifierFlags? = switch trimmed.lowercased() {
        case "control": .control
        case "option": .option
        case "command": .command
        case "shift": .shift
        default: nil
        }
        if let flags {
            return PushToTalkShortcut(keyCode: nil, mouseButton: nil, modifiers: flags.rawValue,
                                      label: symbols(flags.rawValue))
        }
        guard trimmed.count == 1, let code = ansiKeyCodes[trimmed.lowercased()] else { return nil }
        return PushToTalkShortcut(keyCode: code, mouseButton: nil, modifiers: 0, label: trimmed.uppercased())
    }

    static func symbols(_ modifiers: UInt) -> String {
        let flags = NSEvent.ModifierFlags(rawValue: modifiers)
        var text = ""
        if flags.contains(.function) { text += "fn " }
        if flags.contains(.control) { text += "⌃" }
        if flags.contains(.option) { text += "⌥" }
        if flags.contains(.shift) { text += "⇧" }
        if flags.contains(.command) { text += "⌘" }
        return text
    }

    static func keyName(code: UInt16, characters: String?) -> String {
        if Int(code) == kVK_Space { return LocalizedString.string("settings.voice.ptt.space") }
        if let name = specialKeys[Int(code)] { return name }
        if let characters, let scalar = characters.unicodeScalars.first,
           !CharacterSet.controlCharacters.contains(scalar), !characters.isEmpty {
            return characters.uppercased()
        }
        return LocalizedString.string("settings.voice.ptt.keyCode", Int(code))
    }

    private static let specialKeys: [Int: String] = [
        kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_CapsLock: "⇪",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18",
        kVK_F19: "F19", kVK_F20: "F20",
    ]

    private static let ansiKeyCodes: [String: UInt16] = {
        let codes: [(String, Int)] = [
            ("a", kVK_ANSI_A), ("b", kVK_ANSI_B), ("c", kVK_ANSI_C), ("d", kVK_ANSI_D), ("e", kVK_ANSI_E),
            ("f", kVK_ANSI_F), ("g", kVK_ANSI_G), ("h", kVK_ANSI_H), ("i", kVK_ANSI_I), ("j", kVK_ANSI_J),
            ("k", kVK_ANSI_K), ("l", kVK_ANSI_L), ("m", kVK_ANSI_M), ("n", kVK_ANSI_N), ("o", kVK_ANSI_O),
            ("p", kVK_ANSI_P), ("q", kVK_ANSI_Q), ("r", kVK_ANSI_R), ("s", kVK_ANSI_S), ("t", kVK_ANSI_T),
            ("u", kVK_ANSI_U), ("v", kVK_ANSI_V), ("w", kVK_ANSI_W), ("x", kVK_ANSI_X), ("y", kVK_ANSI_Y),
            ("z", kVK_ANSI_Z), ("0", kVK_ANSI_0), ("1", kVK_ANSI_1), ("2", kVK_ANSI_2), ("3", kVK_ANSI_3),
            ("4", kVK_ANSI_4), ("5", kVK_ANSI_5), ("6", kVK_ANSI_6), ("7", kVK_ANSI_7), ("8", kVK_ANSI_8),
            ("9", kVK_ANSI_9),
        ]
        return Dictionary(uniqueKeysWithValues: codes.map { ($0.0, UInt16($0.1)) })
    }()
}

/// Turns the events a recorder sees into a shortcut. Modifiers alone are recorded when they
/// are all released; a key or mouse button is recorded as it goes down. Escape cancels.
struct PushToTalkRecording {
    enum Outcome: Equatable { case pending, recorded(PushToTalkShortcut), cancelled }

    private var pressedModifiers: UInt = 0

    mutating func feed(_ input: PushToTalkInput, characters: String? = nil) -> Outcome {
        switch input {
        case .keyDown(let code, let modifiers):
            if code == UInt16(kVK_Escape) && modifiers == 0 { return .cancelled }
            let label = PushToTalkShortcut.symbols(modifiers) + PushToTalkShortcut.keyName(code: code, characters: characters)
            return .recorded(PushToTalkShortcut(keyCode: code, mouseButton: nil, modifiers: modifiers, label: label))
        case .mouseDown(let button, let modifiers):
            guard (2...4).contains(button) else { return .pending }
            let label = PushToTalkShortcut.symbols(modifiers)
                + LocalizedString.string("settings.voice.ptt.mouseButton", button + 1)
            return .recorded(PushToTalkShortcut(keyCode: nil, mouseButton: button, modifiers: modifiers, label: label))
        case .modifiersChanged(let modifiers):
            if modifiers == 0, pressedModifiers != 0 {
                let recorded = pressedModifiers
                pressedModifiers = 0
                return .recorded(PushToTalkShortcut(keyCode: nil, mouseButton: nil, modifiers: recorded,
                                                    label: PushToTalkShortcut.symbols(recorded)))
            }
            pressedModifiers |= modifiers
            return .pending
        case .keyUp, .mouseUp:
            return .pending
        }
    }
}

/// Watches the configured shortcut while a call is live. Global key events need Accessibility
/// access; without it only in-app key events are observed.
@MainActor final class PushToTalkKeyMonitor {
    private var global: Any?
    private var local: Any?
    private var shortcut: PushToTalkShortcut?
    private var held = false
    private var onChange: ((Bool) -> Void)?
    /// Set by the owner after `start`: a forced release (lost keyUp) must
    /// close the gate at once, without the configured release delay.
    var onForceRelease: (() -> Void)?
    private var resignObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    /// True when events are only observed in-app: resigning active then
    /// loses the keyUp, so the press must be ended there instead.
    private var inAppOnly = false
    var requiresFocus = false
    private let isTrusted: () -> Bool

    init(isTrusted: @escaping () -> Bool = { AXIsProcessTrusted() }) {
        self.isTrusted = isTrusted
    }

    /// Installs both monitors. Returns a note when the shortcut is missing or only in-app
    /// events can be observed.
    @discardableResult
    func start(shortcut: PushToTalkShortcut?, onChange: @escaping (Bool) -> Void) -> String? {
        stop()
        guard let shortcut else {
            onChange(false)
            return LocalizedString.string("settings.voice.ptt.missing")
        }
        self.onChange = onChange
        self.shortcut = shortcut
        inAppOnly = shortcut.needsAccessibility && !isTrusted()
        // Losing app activation in in-app-only mode loses the keyUp with it:
        // end the press there and require a fresh one on return. System
        // sleep stops events in every mode, trusted global monitoring
        // included, so it always forces a release.
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applicationDidResignActive() }
        }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.forceRelease() }
        }
        let mask: NSEvent.EventTypeMask = [.keyDown, .keyUp, .flagsChanged, .otherMouseDown, .otherMouseUp]
        global = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self, !self.inAppOnly else { return }
            self.handle(event)
        }
        local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handle(event)
            return event
        }
        inAppOnly = inAppOnly || global == nil
        if inAppOnly {
            return LocalizedString.string("settings.voice.ptt.inAppOnly")
        }
        return nil
    }

    func stop() {
        if let global { NSEvent.removeMonitor(global) }
        if let local { NSEvent.removeMonitor(local) }
        global = nil
        local = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        resignObserver = nil
        sleepObserver = nil
        onChange = nil
        onForceRelease = nil
        shortcut = nil
        held = false
        inAppOnly = false
    }

    /// App activation was lost. Only in-app-only monitoring can lose the
    /// keyUp here; a trusted global monitor still receives it elsewhere.
    func applicationDidResignActive() {
        if requiresFocus { forceRelease(); return }
        guard inAppOnly || (shortcut?.needsAccessibility == true && !isTrusted()) else { return }
        inAppOnly = true
        forceRelease()
    }

    /// Revocation can prevent keyUp even while the app remains in the background.
    func refreshAccess() {
        guard !inAppOnly, shortcut?.needsAccessibility == true, !isTrusted() else { return }
        inAppOnly = true
        forceRelease()
    }

    /// Ends a held press whose keyUp will never arrive (activation lost in
    /// in-app-only mode, or system sleep): state drops first, then the
    /// owner is told to close at once rather than after its release delay.
    func forceRelease() {
        if held {
            held = false
            onChange?(false)
        }
        // A physical keyUp may already have scheduled a delayed release.
        // Sleep or focus loss must also end that remaining transmission.
        onForceRelease?()
    }

    private func handle(_ event: NSEvent) {
        guard let input = PushToTalkInput(event) else { return }
        noteInput(input)
    }

    /// Applies one model input event. Internal so tests can drive the model
    /// directly, without synthesizing AppKit events.
    func noteInput(_ input: PushToTalkInput) {
        guard let shortcut else { return }
        let next = shortcut.held(after: input, wasHeld: held)
        guard next != held else { return }
        held = next
        onChange?(next)
    }
}

/// Asks macOS for the Accessibility access global key monitoring needs. Shows the system prompt,
/// which links to System Settings.
@MainActor enum PushToTalkAccess {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func request() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }
}
