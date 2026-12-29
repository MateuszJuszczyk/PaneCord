import Foundation
import Testing
@testable import PaneCordKit

@MainActor
struct LocalGameActivityTests {
    @Test func publicRegistryMatchesCompletePathsAndExpiresIndependentlyOfDetection() throws {
        let suite = "LocalGameTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let file = FileManager.default.temporaryDirectory.appending(path: "\(suite)/mac-game-catalog.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let now = Date()
        let catalog = MacGameCatalog(rules: ["_retail_/wow.app": "World of Warcraft",
            "launcher.app/contents/macos/client": "Special Client", "launcher.app": "Generic Game"], fetched: now)
        // A catalog an older build left in UserDefaults moves to the file and the key goes.
        defaults.set(try JSONEncoder().encode(catalog), forKey: MacGameCatalog.key)
        MacGameCatalog.migrateLegacy(from: defaults, to: file)
        #expect(defaults.data(forKey: MacGameCatalog.key) == nil)
        let saved = try #require(MacGameCatalog.cached(at: file))
        #expect(saved.fresh(at: now))
        #expect(!saved.fresh(at: now.addingTimeInterval(7 * 86400)))
        let root = URL(fileURLWithPath: "/Applications")
        #expect(saved.name(for: root.appending(path: "_retail_/WoW.app"), executable: nil) == "World of Warcraft")
        #expect(saved.name(for: root.appending(path: "not_retail_/WoW.app"), executable: nil) == nil)
        #expect(saved.name(for: root.appending(path: "NotLauncher.app"), executable: nil) == nil)
        let launcher = root.appending(path: "Launcher.app")
        #expect(saved.name(for: launcher, executable: launcher.appending(path: "Contents/MacOS/Client")) == "Special Client")
    }

    @Test func onlyGameBundleMetadataProvidesAName() {
        #expect(RunningGames.gameName(category: "public.app-category.games", displayName: "  Chess ") == "Chess")
        #expect(RunningGames.gameName(category: "public.app-category.strategy-games", displayName: "Chess") == "Chess")
        for category in [nil, "public.app-category.entertainment", "other.strategy-games"] {
            #expect(RunningGames.gameName(category: category, displayName: "Chess") == nil)
        }
        for name in [nil, "", "/Applications/Game.app", "C:\\private", "a\nb", String(repeating: "a", count: 129)] {
            #expect(RunningGames.gameName(category: "public.app-category.games", displayName: name) == nil)
        }
    }

    @Test func accountOptInControlsObservationAndClearsPendingPresence() throws {
        let suite = "LocalGameTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var starts = 0
        var stops = 0
        var observed: ((String?) -> Void)?
        var published: [String] = []
        let games = LocalGameActivity(defaults: defaults, observe: { changed in
            observed = changed
            starts += 1
            changed("Chess")
            return { stops += 1 }
        }, publish: { account, name in published.append("\(account) \(name ?? "clear")") })
        games.configure(account: 1, allowed: true)
        #expect(starts == 0)
        games.configure(account: 1, allowed: false)
        games.setEnabled(true)
        #expect(starts == 0)
        games.configure(account: 1, allowed: true)
        observed?("Chess")
        observed?("A second game")
        games.configure(account: 1, allowed: false)
        observed?("Late notification")
        #expect(published == ["1 Chess", "1 clear"])
        #expect(stops == 1)
        games.configure(account: 1, allowed: true)
        games.configure(account: nil, allowed: false)
        games.configure(account: 2, allowed: true)
        #expect(!games.enabled)
        #expect(starts == 2 && stops == 2)
        games.configure(account: 1, allowed: true)
        #expect(games.enabled)
        games.setEnabled(false)
        #expect(starts == 3 && stops == 3)
        #expect(published == ["1 Chess", "1 clear", "1 Chess", "1 clear", "1 Chess", "1 clear"])
    }

    @Test func aStaleCoalescedUpdateDoesNotPublishUnderASwitchedAccount() async throws {
        let suite = "LocalGameTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "localGameDetection.1")
        defaults.set(true, forKey: "localGameDetection.2")
        var observed: ((String?) -> Void)?
        var published: [String] = []
        let games = LocalGameActivity(defaults: defaults, observe: { changed in
            observed = changed
            return { }
        }, publish: { account, name in published.append("\(account) \(name ?? "clear")") })

        games.configure(account: 1, allowed: true)
        observed?("Chess")
        #expect(published == ["1 Chess"])
        observed?("Go")

        games.configure(account: 2, allowed: true)
        observed?("Chess")
        observed?("Go")
        // The update is due five seconds after the last one, and a busy machine runs it later.
        // The departed account's update was due first, so it would be here by then too.
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(30)
        while !published.contains("2 Go"), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(!published.contains("1 Go"))
        #expect(published.contains("2 Chess"))
        #expect(published.contains("2 Go"))
    }
}
