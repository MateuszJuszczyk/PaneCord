import Foundation
import Testing
@testable import PaneCordKit

@Suite @MainActor struct ThreadAdministrationTests {
    @Test func standalonePublicPrivateAndExplicitLockLifecycle() async throws {
        let client = MockDiscordClient(messagesPerChannel: 2)
        let model = AppModel(service: client, persistsAppearance: false)
        await model.bootstrap()
        let parent = try #require(model.selectedChannel)
        for privateThread in [false, true] {
            let thread = try await client.createStandaloneThread(parent: parent, name: "Discussion", privateThread: privateThread, invitable: true)
            #expect(thread.threadKind == (privateThread ? .private : .public))
            #expect(try await client.activeThreads(guild: parent.guildID, parent: parent.id).contains { $0.id == thread.id })
            #expect(try await client.messages(channel: thread.id, before: nil, limit: 10).isEmpty)
            #expect(await model.performThreadAction(.lock(true), thread: thread, parent: parent.id, guild: parent.guildID))
            #expect(await client.mockThreadLocked(thread.id) == true)
            #expect(await model.performThreadAction(.lock(false), thread: thread, parent: parent.id, guild: parent.guildID))
            #expect(await client.mockThreadLocked(thread.id) == false)
        }
    }
    @Test func selectionChangeRejectsLateLockPublication() async throws {
        let client = MockDiscordClient(messagesPerChannel: 2)
        let model = AppModel(service: client, persistsAppearance: false)
        await model.bootstrap()
        let parent = try #require(model.selectedChannel)
        let thread = try await client.createStandaloneThread(parent: parent, name: "Discussion", privateThread: false, invitable: false)
        await client.setLatency(.milliseconds(100))
        let action = Task { await model.performThreadAction(.lock(true), thread: thread, parent: parent.id, guild: parent.guildID) }
        for _ in 0..<100 where model.threadActions[thread.id] != .pending { await Task.yield() }
        #expect(model.threadActions[thread.id] == .pending)
        await model.selectFriends()
        #expect(await action.value == false)
        #expect(model.threadActions[thread.id] == nil)
    }
}
