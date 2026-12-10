import Foundation
import Testing
@testable import PaneCordKit

@MainActor
struct ActivitySettingsTests {
    private func defaults(_ name: String = UUID().uuidString) -> UserDefaults {
        let defaults = UserDefaults(suiteName: "ActivitySettingsTests.\(name)")!
        defaults.removePersistentDomain(forName: "ActivitySettingsTests.\(name)")
        return defaults
    }

    private final class Sent {
        var activities: [CustomActivity?] = []
        var fails = false
    }

    @Test func sharingPersistsPerAccountAndStoppingKeepsTheDraft() async {
        let store = defaults()
        let sent = Sent()
        let apply: (Snowflake, CustomActivity?) async throws -> Void = { _, activity in
            if sent.fails { throw DiscordServiceError.unknownChannel }
            sent.activities.append(activity)
        }
        let presence = CustomPresence(defaults: store, apply: apply)
        presence.configure(account: 7)
        var activity = CustomActivity()
        activity.name = "Writing"
        await presence.start(activity)
        #expect(presence.isEnabled && presence.error == nil)
        #expect(sent.activities.last??.name == "Writing")
        #expect(sent.activities.last??.appliedAt != nil)

        sent.fails = true
        activity.name = "Rejected"
        await presence.start(activity)
        #expect(presence.error != nil)
        #expect(presence.isEnabled)

        sent.fails = false
        await presence.stop()
        #expect(!presence.isEnabled && presence.error == nil)
        #expect(sent.activities.last == .some(nil))

        let restored = CustomPresence(defaults: store, apply: apply)
        restored.configure(account: 7)
        // The refused name stays in the editor for correcting.
        #expect(restored.draft.name == "Rejected")
        #expect(!restored.isEnabled)
        restored.configure(account: 8)
        #expect(restored.draft.name.isEmpty)
    }

    @Test func registeredGamesRenameDetectionAndSurviveRestart() throws {
        let store = defaults()
        let registry = RegisteredGames(defaults: store)
        #expect(!registry.register(path: "/Applications/Editor.app", name: "  ", manual: true))
        #expect(!registry.register(path: "/Applications/Editor.app", name: "a/b", manual: true))
        #expect(registry.register(path: "/Applications/Editor.app", name: " Modding ", manual: true))
        #expect(registry.register(path: "/Applications/Editor.app", name: "Level Design", manual: false))
        #expect(registry.games == [RegisteredGame(path: "/Applications/Editor.app", name: "Level Design", manual: true)])
        #expect(RunningGames.name(of: URL(fileURLWithPath: "/Applications/Editor.app"), executable: nil,
                                  catalog: nil, registry: registry) == "Level Design")
        #expect(RegisteredGames(defaults: store).games == registry.games)
        registry.remove(path: "/Applications/Editor.app")
        #expect(RegisteredGames(defaults: store).games.isEmpty)
    }

    @Test func spotifyArtistsAndTimesRead() {
        #expect(SpotifyActivityCard.artists("One; Two ;") == "One, Two")
        #expect(SpotifyActivityCard.artists("") == nil)
        #expect(SpotifyActivityCard.clock(205) == "3:25")
    }
}
