import Foundation
import Testing
@testable import PaneCordKit

/// Where the account cannot write, the field for a message gives way to the reason.
@Suite @MainActor struct ComposerLockTests {
    private func opened(_ service: MockDiscordClient) async throws -> (AppModel, Channel) {
        let model = AppModel(service: service, persistsAppearance: false, persistsDrafts: false)
        await model.bootstrap()
        let channel = try #require(model.channelsByGuild.values.joined().first { $0.kind == .text })
        await model.select(scope: .guild(channel.guildID))
        return (model, channel)
    }

    @Test func onlyACertainNoLocks() async throws {
        let service = MockDiscordClient()
        let (model, channel) = try await opened(service)
        for (state, lock) in [(ChannelVisibilityState.denied, ComposerLock.noPermission), (.unknown, nil), (.denied, .noPermission), (.allowed, nil)] {
            await service.setChannelPermission(.sendMessages, channel: channel.id, state: state)
            await model.refreshComposerLock(channel.id)
            #expect(model.composerLocks[channel.id] == lock, "\(state)")
        }
    }

    @Test func openingAChannelReadsItsLock() async throws {
        let service = MockDiscordClient()
        let (model, channel) = try await opened(service)
        let other = try #require(model.channelsByGuild[channel.guildID]?.first { $0.kind == .text && $0.id != model.selectedChannelID })
        await service.setChannelPermission(.sendMessages, channel: other.id, state: .denied)
        await model.select(channel: other.id)
        for _ in 0..<200 where model.composerLocks[other.id] == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.composerLocks[other.id] == .noPermission)
    }

    /// Writing in a thread has its own permission, and a locked one is for those who manage threads.
    @Test func aThreadFollowsItsOwnPermissions() async throws {
        let service = MockDiscordClient()
        let (model, channel) = try await opened(service)
        var thread = Channel(id: 990_001, guildID: channel.guildID, name: "plans", kind: .text, parentID: channel.id, position: 0)
        thread.threadKind = .public
        model.threads[thread.id] = thread
        await service.setChannelPermission(.sendMessages, channel: thread.id, state: .denied)
        await service.setChannelPermission(.sendMessagesInThreads, channel: thread.id, state: .allowed)
        await service.setChannelPermission(.manageThreads, channel: thread.id, state: .denied)
        await model.refreshComposerLock(thread.id)
        #expect(model.composerLocks[thread.id] == nil)

        thread.threadLocked = true
        model.threads[thread.id] = thread
        await model.refreshComposerLock(thread.id)
        #expect(model.composerLocks[thread.id] == .lockedThread)
        await service.setChannelPermission(.manageThreads, channel: thread.id, state: .allowed)
        await model.refreshComposerLock(thread.id)
        #expect(model.composerLocks[thread.id] == nil)
        await service.setChannelPermission(.sendMessagesInThreads, channel: thread.id, state: .denied)
        await model.refreshComposerLock(thread.id)
        #expect(model.composerLocks[thread.id] == .noPermission)
    }

    @Test func aDirectMessageIsNeverLocked() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false, persistsDrafts: false)
        await model.bootstrap()
        let conversation = try #require(model.privateChannels.first)
        await model.refreshComposerLock(conversation.id)
        #expect(model.composerLocks[conversation.id] == nil)
    }
}
