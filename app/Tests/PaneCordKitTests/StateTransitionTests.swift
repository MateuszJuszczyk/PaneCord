import Foundation
import Testing
@testable import PaneCordKit

/// Loading-vs-empty state for surfaces that used to flash their empty state (or a blank
/// area) while the first page was still in flight.
@Suite struct StateTransitionTests {
    private func seededChannel(_ client: MockDiscordClient) async throws -> Snowflake {
        let guild = try await client.guilds().first!.allGuilds.first!
        return try await client.channels(guild: guild.id).first { $0.kind.isMessageable }!.id
    }

    @MainActor @Test func timelineShowsInitialLoadingUntilTheFirstPageLands() async throws {
        let empty = MockDiscordClient(messagesPerChannel: 0)
        let emptyChannel = try await seededChannel(empty)
        let emptyTimeline = ChannelTimeline(channelID: emptyChannel, service: empty)
        #expect(emptyTimeline.showsInitialLoading)
        #expect(emptyTimeline.isLoadingInitial == false)
        await emptyTimeline.loadInitial()
        #expect(emptyTimeline.isLoaded)
        #expect(emptyTimeline.messages.isEmpty)
        #expect(!emptyTimeline.showsInitialLoading)

        let seeded = MockDiscordClient()
        let seededChannelID = try await seededChannel(seeded)
        let seededTimeline = ChannelTimeline(channelID: seededChannelID, service: seeded)
        #expect(seededTimeline.showsInitialLoading)
        await seededTimeline.loadInitial()
        #expect(!seededTimeline.messages.isEmpty)
        #expect(!seededTimeline.showsInitialLoading)
    }
}
