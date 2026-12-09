import AppKit
import Observation

/// A game the person registered by hand, or a new name for a detected one. Entries are keyed by
/// application path, so renaming survives the app restarting.
public struct RegisteredGame: Codable, Hashable, Identifiable, Sendable {
    public var path: String
    public var name: String
    /// True when added by hand: it counts as a game even though the system does not say so.
    public var manual: Bool
    public var id: String { path }
    public init(path: String, name: String, manual: Bool) {
        self.path = path; self.name = name; self.manual = manual
    }
}

@MainActor @Observable
public final class RegisteredGames {
    public static let shared = RegisteredGames()
    static let didChange = Notification.Name("PaneCordRegisteredGamesChanged")
    private static let key = "PaneCord.registeredGames"
    private static let limit = 200

    @ObservationIgnored private let defaults: UserDefaults
    public private(set) var games: [RegisteredGame]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        games = defaults.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode([RegisteredGame].self, from: $0) } ?? []
    }

    public func entry(path: String) -> RegisteredGame? { games.first { $0.path == path } }

    /// Whether a name can be shared as a presence: the same rules the core enforces.
    public static func validName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.unicodeScalars.count <= 128
            && !trimmed.contains("/") && !trimmed.contains("\\")
            && !trimmed.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    /// Adds or renames one game. A refused name changes nothing.
    @discardableResult
    public func register(path: String, name: String, manual: Bool) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty, Self.validName(name) else { return false }
        if let index = games.firstIndex(where: { $0.path == path }) {
            games[index].name = name
            games[index].manual = games[index].manual || manual
        } else {
            guard games.count < Self.limit else { return false }
            games.append(RegisteredGame(path: path, name: name, manual: manual))
        }
        save()
        return true
    }

    public func remove(path: String) {
        let before = games.count
        games.removeAll { $0.path == path }
        if games.count != before { save() }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(games) { defaults.set(data, forKey: Self.key) }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}
