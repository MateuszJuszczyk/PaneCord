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
    /// One load per sound at a time, shared by prefetch and play.
    private static var loading: [DiscordSound: Task<SoundBox?, Never>] = [:]

    /// Nothing plays outside the bundled app, which keeps test runs silent and offline.
    private static var isAudible: Bool { Bundle.main.bundleIdentifier?.hasPrefix("app.panecord.") == true }

    /// Loads every sound in parallel off the main actor; playing never waits for it.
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
        let task = Self.loading[self] ?? {
            let asset = asset
            let task = Task.detached(priority: .utility) { await Self.fetch(asset) }
            Self.loading[self] = task
            return task
        }()
        let box = await task.value
        guard !task.isCancelled else { return nil }
        if Self.loading[self] == task { Self.loading[self] = nil }
        if let sound = Self.loaded[self] { return sound }
        Self.loaded[self] = box?.sound
        return box?.sound
    }

    /// An NSSound made off the main actor and handed over once; nothing else touches it meanwhile.
    final class SoundBox: @unchecked Sendable {
        let sound: NSSound
        init(_ sound: NSSound) { self.sound = sound }
    }

    private nonisolated static let downloads = BoundedMediaDownload()

    static func retireDownloads() {
        for task in loading.values { task.cancel() }
        loading.removeAll()
        downloads.invalidate()
    }

    /// File checks, download, disk write and decoding, all off the main actor.
    private nonisolated static func fetch(_ asset: String) async -> SoundBox? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let source = URL(string: "https://discord.com/assets/\(asset).mp3") else { return nil }
        let folder = caches.appending(path: "PaneCord/Sounds")
        let file = folder.appending(path: "\(asset).mp3")
        if !FileManager.default.fileExists(atPath: file.path) {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCredentialStorage = nil
            configuration.httpShouldSetCookies = false
            let result = await downloads.fetch(source, limit: 999_999, configuration: configuration,
                                               allowsURL: { $0 == source })
            guard case .data(let data) = result, !data.isEmpty, !Task.isCancelled else { return nil }
            try? PrivateCacheFile.ensureDirectory(folder)
            try? PrivateCacheFile.write(data, to: file)
        }
        PrivateCacheFile.tighten(file)
        return NSSound(contentsOf: file, byReference: false).map(SoundBox.init)
    }
}
