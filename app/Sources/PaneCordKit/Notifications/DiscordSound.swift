import AppKit

/// One ringtone for all visible windows. A load that finishes after the last
/// window was dismissed must not start playing, even if a new call has arrived.
struct RingtoneRequests {
    private var owners: Set<UUID> = []
    private(set) var ticket: UUID?

    func contains(_ window: UUID) -> Bool { owners.contains(window) }

    mutating func update(_ window: UUID, ringing: Bool) {
        if ringing {
            if owners.isEmpty { ticket = UUID() }
            owners.insert(window)
        } else {
            owners.remove(window)
            if owners.isEmpty { ticket = nil }
        }
    }
}

/// macOS alert sounds stay on the system volume.
@MainActor
enum DiscordSound: CaseIterable {
    case message, incomingCall, outgoingCall, userJoin, userLeave, disconnect, mute, unmute, deafen, undeafen

    /// Base name of the system AIFF file, or one of the two ringtones arranged from Hero.
    var asset: String {
        switch self {
        case .message: "Ping"
        case .incomingCall: Self.ringtone
        case .outgoingCall: Self.ringback
        case .userJoin: "Glass"
        case .userLeave: "Pop"
        case .disconnect: "Basso"
        case .mute: "Tink"
        case .unmute: "Bottle"
        case .deafen: "Funk"
        case .undeafen: "Purr"
        }
    }

    private nonisolated static let ringtone = "Ringtone", ringback = "Ringback"
    private static var loaded: [DiscordSound: NSSound] = [:]
    /// One load per sound at a time, shared by prefetch and play.
    private static var loading: [DiscordSound: Task<Data?, Never>] = [:]

    /// Nothing plays outside the bundled app, which keeps test runs silent and offline.
    private static var isAudible: Bool { Bundle.main.bundleIdentifier?.hasPrefix("app.panecord.") == true }

    /// Fetches sound bytes in parallel off the main actor and decodes each `NSSound` serially
    /// on `@MainActor`; playing never waits for prefetch.
    static func prefetch() async {
        guard isAudible else { return }
        await withTaskGroup(of: Void.self) { group in
            for sound in allCases { group.addTask { _ = await sound.load() } }
        }
    }

    func play() {
        guard Self.isAudible else { return }
        Task {
            if let sound = await load() {
                sound.stop()
                sound.play()
            } else if self == .message {
                // If the system file cannot be decoded: still say that something arrived.
                NSSound(named: "Ping")?.play()
            }
        }
    }

    private static var ringtones: [DiscordSound: RingtoneRequests] = [:]

    /// Repeats this sound for as long as any window asks for it.
    func setRinging(_ enabled: Bool, for window: UUID) {
        let previous = Self.ringtones[self]?.ticket
        Self.ringtones[self, default: RingtoneRequests()].update(window, ringing: enabled)
        let current = Self.ringtones[self]?.ticket
        guard Self.isAudible, previous != current else { return }
        guard let ticket = current else {
            Self.loaded[self]?.loops = false
            Self.loaded[self]?.stop()
            return
        }
        Task {
            guard let sound = await load(), Self.ringtones[self]?.ticket == ticket else { return }
            sound.loops = true
            sound.play()
        }
    }

    func isRinging(for window: UUID) -> Bool { Self.ringtones[self]?.contains(window) == true }

    /// Fetches raw bytes off the main actor, then constructs `NSSound` on `@MainActor`.
    /// Concurrent `NSSound` initialization off the main thread races inside AVFAudio's
    /// unsynchronized `FileTypeConstant` dictionary cache and aborts the process.
    func load(fetch: @escaping @Sendable (String) async -> Data? = DiscordSound.fetch) async -> NSSound? {
        if let sound = Self.loaded[self] { return sound }
        let task = Self.loading[self] ?? {
            let asset = asset
            let task = Task.detached(priority: .utility) { await fetch(asset) }
            Self.loading[self] = task
            return task
        }()
        let data = await task.value
        guard !task.isCancelled else { return nil }
        if Self.loading[self] == task { Self.loading[self] = nil }
        if let sound = Self.loaded[self] { return sound }
        guard let data, !data.isEmpty, let sound = NSSound(data: data) else { return nil }
        Self.loaded[self] = sound
        return sound
    }

    static func clearLoadedCacheForTesting() {
        for task in loading.values { task.cancel() }
        loading.removeAll()
        loaded.removeAll()
    }

    private nonisolated static func fetch(_ asset: String) async -> Data? {
        let rings = asset == ringtone || asset == ringback
        let file = URL(fileURLWithPath: "/System/Library/Sounds/\(rings ? "Hero" : asset).aiff")
        if rings, let wav = (asset == ringtone ? Ringtone.incoming : .outgoing).wav(from: file) { return wav }
        // Hero as it is still rings if it could not be arranged.
        return try? Data(contentsOf: file)
    }
}
