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

    @Test func memberListIsLoadingUntilTheDirectoryAnswers() {
        // No presentation yet in a guild: the fetch is still out, not an empty directory.
        #expect(MemberListView.status(presentationLoading: nil, isGuildScope: true, hasSections: false, hasSearchResults: false, isSearchLoading: false) == .loading)
        #expect(MemberListView.status(presentationLoading: true, isGuildScope: true, hasSections: false, hasSearchResults: false, isSearchLoading: false) == .loading)
        // A search still in flight is loading too, even over an empty directory.
        #expect(MemberListView.status(presentationLoading: false, isGuildScope: true, hasSections: false, hasSearchResults: false, isSearchLoading: true) == .loading)
        // Only a finished load may call the directory empty.
        #expect(MemberListView.status(presentationLoading: false, isGuildScope: true, hasSections: false, hasSearchResults: false, isSearchLoading: false) == .empty)
        #expect(MemberListView.status(presentationLoading: false, isGuildScope: true, hasSections: false, hasSearchResults: true, isSearchLoading: false) == .noMatches)
        // Sections on screen win over every placeholder, including a refresh in flight.
        #expect(MemberListView.status(presentationLoading: true, isGuildScope: true, hasSections: true, hasSearchResults: false, isSearchLoading: false) == .content)
        // Outside a guild there is no presentation to wait for.
        #expect(MemberListView.status(presentationLoading: nil, isGuildScope: false, hasSections: false, hasSearchResults: false, isSearchLoading: false) == .empty)
    }
}
