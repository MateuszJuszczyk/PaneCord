import Foundation
import Testing
@testable import PaneCordKit

@Suite struct RestrictedGuildsTests {
    @Test func togglingAddsAGuildInNumericOrder() {
        #expect(RestrictedGuilds.toggling(7, in: []) == [7])
        #expect(RestrictedGuilds.toggling(5, in: [7]) == [5, 7])
        #expect(RestrictedGuilds.toggling(9, in: [5, 7]) == [5, 7, 9])
        // Numeric, not lexicographic: 100 sorts after 30.
        #expect(RestrictedGuilds.toggling(100, in: [30]) == [30, 100])
    }

    @Test func togglingRemovesAGuildThatIsAlreadySelected() {
        #expect(RestrictedGuilds.toggling(7, in: [5, 7, 9]) == [5, 9])
        #expect(RestrictedGuilds.toggling(5, in: [5]) == [])
    }

    @Test func togglingIsItsOwnInverse() {
        let once = RestrictedGuilds.toggling(7, in: [5])
        #expect(RestrictedGuilds.toggling(7, in: once) == [5])
    }

    @Test func aSelectionAtTheCapRefusesToGrow() {
        let full = Array(1...UInt64(RestrictedGuilds.limit))
        #expect(RestrictedGuilds.toggling(9_999, in: full) == full)
        // Removing still works at the cap.
        #expect(RestrictedGuilds.toggling(1, in: full).count == RestrictedGuilds.limit - 1)
    }

    @Test func candidatesFlattenFoldersInRailOrder() {
        let first = Guild(id: 1, name: "One", iconHue: 0)
        let second = Guild(id: 2, name: "Two", iconHue: 0)
        let third = Guild(id: 3, name: "Three", iconHue: 0)
        let nodes: [GuildNode] = [
            .guild(first),
            .folder(GuildFolder(id: 9, name: "Group", hue: 0, guilds: [second, third])),
        ]
        #expect(RestrictedGuilds.candidates(nodes).map(\.id) == [1, 2, 3])
        #expect(RestrictedGuilds.candidates([]).isEmpty)
    }
}
