import PaneCordCore
import AppKit

/// The sounds of Discord's own client. They are Discord's, so none ships with PaneCord: each
/// is fetched from discord.com once, without credentials, and kept in the caches folder.
@MainActor
enum DiscordSound: CaseIterable {
    case message, incomingCall, userJoin, userLeave, disconnect, mute, unmute, deafen, undeafen

    /// The file name under `discord.com/assets`, as Discord's web client names it.
    var asset: String {
        switch self {
        case .message: "3ed22d14f3c30bc4"
        case .incomingCall: "c2a7111bb44b8da0"
        case .userJoin: "b135ff6c8e091b43"
        case .userLeave: "7b9a183742515fc2"
        case .disconnect: "dd0911025fe00b2e"
        case .mute: "2d3b4ba32c34c862"
        case .unmute: "e74c4a06134a20e4"
        case .deafen: "529ff198eac567af"
        case .undeafen: "b150f03c89944403"
        }
    }

    private static var loaded: [DiscordSound: NSSound] = [:]

    /// Nothing plays outside the bundled app, which keeps test runs silent and offline.
    private static var isAudible: Bool { Bundle.main.bundleIdentifier?.hasPrefix("app.panecord.") == true }

    static func prefetch() async {
        guard isAudible else { return }
        for sound in allCases { _ = await sound.load() }
    }

    func play() {
        guard Self.isAudible else { return }
        Task {
            if let sound = await load() {
                sound.stop()
                sound.play()
            } else if self == .message {
                // Offline before the first fetch: still say that something arrived.
                NSSound(named: "Ping")?.play()
            }
        }
    }

    /// Repeats until `stop`, for a ringing call.
    func loop() {
        guard Self.isAudible else { return }
        Task {
            guard let sound = await load() else { return }
            sound.loops = true
            sound.play()
        }
    }

    func stop() {
        Self.loaded[self]?.loops = false
        Self.loaded[self]?.stop()
    }

    private func load() async -> NSSound? {
        if let sound = Self.loaded[self] { return sound }
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let source = URL(string: "https://discord.com/assets/\(asset).mp3") else { return nil }
        let folder = caches.appending(path: "PaneCord/Sounds")
        let file = folder.appending(path: "\(asset).mp3")
        if !FileManager.default.fileExists(atPath: file.path) {
            let configuration = URLSessionConfiguration.ephemeral
            NetworkProxy.current?.apply(to: configuration)
            let session = URLSession(configuration: configuration)
            defer { session.finishTasksAndInvalidate() }
            guard let (data, response) = try? await session.data(from: source),
                  (response as? HTTPURLResponse)?.statusCode == 200, data.count < 1_000_000 else { return nil }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        let sound = NSSound(contentsOf: file, byReference: false)
        Self.loaded[self] = sound
        return sound
    }
}
