import Foundation

import Testing
@testable import PaneCordKit

@Test @MainActor func mockThreadNavigationLoadsTimeline() async throws {
    let service = MockDiscordClient(now: Date(timeIntervalSince1970: 1_700_000_000), messagesPerChannel: 5)
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    let parent = try #require(model.selectedChannel)
    let threads = try await service.activeThreads(guild: parent.guildID, parent: parent.id)
    let thread = try #require(threads.first)
    #expect(thread.parentID == parent.id)
    await model.openThread(thread, parent: parent.id, guild: parent.guildID)
    #expect(model.selectedChannel?.id == thread.id)
    #expect(model.selectedTimeline?.messages.count == 5)
    await model.openThread(thread, parent: parent.id, guild: parent.guildID)
    #expect(model.selectedChannelID == thread.id)
}
