import Foundation
import Testing
@testable import PaneCordKit

/// A mock account whose stage calls fail on demand, so the model's error surfacing is
/// reachable without a live stage.
private actor StageService: DiscordClientService {
    let base = MockDiscordClient()
    private var failing = true

    func setFailing(_ value: Bool) { failing = value }

    func currentUser() async throws -> User { try await base.currentUser() }
    func guilds() async throws -> [GuildNode] { try await base.guilds() }
    func channels(guild: Snowflake) async throws -> [Channel] { try await base.channels(guild: guild) }
    func privateChannels() async throws -> [PrivateChannel] { try await base.privateChannels() }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        try await base.messages(channel: channel, before: before, limit: limit)
    }
    func members(guild: Snowflake) async throws -> [Member] { try await base.members(guild: guild) }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        try await base.sendMessage(channel: channel, draft: draft)
    }
    func stageInstance(channel: Snowflake) async throws -> StageInstance? {
        if failing { throw DiscordServiceError.sendFailed("stage unavailable") }
        return try await base.stageInstance(channel: channel)
    }
    func startStage(channel: Snowflake, topic: String, privacyLevel: UInt8?, sendStartNotification: Bool?) async throws -> StageInstance {
        if failing { throw DiscordServiceError.sendFailed("stage unavailable") }
        return try await base.startStage(channel: channel, topic: topic, privacyLevel: privacyLevel,
                                         sendStartNotification: sendStartNotification)
    }
    func modifyStage(channel: Snowflake, topic: String?, privacyLevel: UInt8?) async throws -> StageInstance {
        if failing { throw DiscordServiceError.sendFailed("stage unavailable") }
        return try await base.modifyStage(channel: channel, topic: topic, privacyLevel: privacyLevel)
    }
    func endStage(channel: Snowflake) async throws {
        if failing { throw DiscordServiceError.sendFailed("stage unavailable") }
        try await base.endStage(channel: channel)
    }
}

/// Implements only the required surface, so the stage methods fall back to the protocol defaults.
private struct BareStageService: DiscordClientService {
    func currentUser() async throws -> User { User(id: 1, username: "bare", displayName: "Bare", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        throw DiscordServiceError.sendFailed("no transport")
    }
}

private func guildIDs(_ service: any DiscordClientService) async throws -> [Snowflake] {
    try await service.guilds().flatMap(\.allGuilds).map(\.id)
}

/// The first guild's stage channel, which the mock seeds as live.
private func liveStageChannel(_ service: any DiscordClientService) async throws -> Snowflake {
    let guild = try #require(try await guildIDs(service).first)
    return try #require(try await service.channels(guild: guild).first { $0.kind == .stage }?.id)
}

/// A stage channel with no live instance, so a start is reachable.
private func idleStageChannel(_ service: any DiscordClientService) async throws -> Snowflake {
    let guild = try #require(try await guildIDs(service).dropFirst().first)
    return try #require(try await service.channels(guild: guild).first { $0.kind == .stage }?.id)
}

@Suite struct StageInstanceTests {
    @Test func mockSeedsALiveStageInTheFirstGuildOnly() async throws {
        let mock = MockDiscordClient()
        let stage = try await liveStageChannel(mock)
        let instance = try #require(try await mock.stageInstance(channel: stage))
        #expect(instance.id != 0)
        #expect(instance.channelID == stage)
        #expect(instance.topic.isEmpty == false)
        #expect(instance.privacyLevel == .guildOnly)
        #expect(instance.discoverableDisabled == false)

        let idle = try await idleStageChannel(mock)
        #expect(try await mock.stageInstance(channel: idle) == nil)
    }

    @Test func aChannelThatIsNotAStageIsRejected() async throws {
        let mock = MockDiscordClient()
        let guild = try #require(try await guildIDs(mock).first)
        let text = try #require(try await mock.channels(guild: guild).first { $0.kind == .text }?.id)
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.stageInstance(channel: text)
        }
    }

    @Test func startModifyAndEndRoundTrip() async throws {
        let mock = MockDiscordClient()
        let stage = try await idleStageChannel(mock)

        let started = try await mock.startStage(channel: stage, topic: "Launch party",
                                                privacyLevel: 1, sendStartNotification: true)
        #expect(started.topic == "Launch party")
        #expect(started.privacyLevel == .everyone)
        #expect(try await mock.stageInstance(channel: stage) == started)

        let modified = try await mock.modifyStage(channel: stage, topic: "Launch party, part two", privacyLevel: 2)
        #expect(modified.id == started.id)
        #expect(modified.topic == "Launch party, part two")
        #expect(modified.privacyLevel == .guildOnly)
        #expect(try await mock.stageInstance(channel: stage) == modified)

        try await mock.endStage(channel: stage)
        #expect(try await mock.stageInstance(channel: stage) == nil)
    }

    @Test func startingTwiceIsRejected() async throws {
        let mock = MockDiscordClient()
        let stage = try await liveStageChannel(mock)
        await #expect(throws: DiscordServiceError.self) {
            _ = try await mock.startStage(channel: stage, topic: "Again", privacyLevel: nil, sendStartNotification: nil)
        }
        #expect(try await mock.stageInstance(channel: stage)?.topic != "Again")
    }

    @Test func endingAStageThatIsNotLiveIsRejected() async throws {
        let mock = MockDiscordClient()
        let stage = try await idleStageChannel(mock)
        await #expect(throws: DiscordServiceError.self) {
            try await mock.endStage(channel: stage)
        }
    }

    @Test func zeroChannelIsRejected() async throws {
        let mock = MockDiscordClient()
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.stageInstance(channel: 0)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.startStage(channel: 0, topic: "Topic", privacyLevel: nil, sendStartNotification: nil)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyStage(channel: 0, topic: "Topic", privacyLevel: nil)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.endStage(channel: 0)
        }
    }

    @Test func topicLengthIsLimited() async throws {
        #expect(StageInstance.validationFailure(topic: "") == .emptyTopic)
        #expect(StageInstance.validationFailure(topic: String(repeating: "a", count: 120)) == nil)
        #expect(StageInstance.validationFailure(topic: String(repeating: "a", count: 121)) == .topicTooLong)
        #expect(StageInstance.validationFailure(topic: "line\nbreak") == .controlCharacter)

        let mock = MockDiscordClient()
        let stage = try await idleStageChannel(mock)
        await #expect(throws: DiscordServiceError.self) {
            _ = try await mock.startStage(channel: stage, topic: String(repeating: "a", count: 121),
                                          privacyLevel: nil, sendStartNotification: nil)
        }
        let started = try await mock.startStage(channel: stage, topic: String(repeating: "a", count: 120),
                                                privacyLevel: nil, sendStartNotification: nil)
        #expect(started.topic.count == 120)
    }

    @Test func protocolDefaultsThrow() async throws {
        let service = BareStageService()
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.stageInstance(channel: 1)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.startStage(channel: 1, topic: "Topic", privacyLevel: nil, sendStartNotification: nil)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.modifyStage(channel: 1, topic: "Topic", privacyLevel: nil)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            try await service.endStage(channel: 1)
        }
    }
}

@MainActor @Suite struct StageModelTests {
    @Test func cacheFollowsEachSuccessfulChange() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        let stage = try await idleStageChannel(mock)

        await model.loadStageInstance(channel: stage)
        #expect(model.stageInstances[stage] == nil)
        #expect(model.stageError == nil)

        await model.startStage(stage, topic: "Launch party", privacyLevel: .everyone)
        #expect(model.stageInstances[stage]?.topic == "Launch party")
        #expect(model.stageInstances[stage]?.privacyLevel == .everyone)
        #expect(model.stageError == nil)

        await model.modifyStage(stage, topic: "Launch party, part two", privacyLevel: nil)
        #expect(model.stageInstances[stage]?.topic == "Launch party, part two")
        #expect(model.stageError == nil)

        await model.endStage(stage)
        #expect(model.stageInstances[stage] == nil)
        #expect(model.stageError == nil)
    }

    @Test func failureSetsStageErrorAndTheNextSuccessClearsIt() async throws {
        let service = StageService()
        let model = AppModel(service: service, persistsAppearance: false)
        let stage = try await liveStageChannel(service)

        await model.loadStageInstance(channel: stage)
        #expect(model.stageError != nil)
        #expect(model.stageInstances[stage] == nil)

        await service.setFailing(false)
        await model.loadStageInstance(channel: stage)
        #expect(model.stageError == nil)
        #expect(model.stageInstances[stage]?.topic.isEmpty == false)
    }

    @Test func anInvalidTopicIsRefusedBeforeTheCall() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        let stage = try await idleStageChannel(mock)

        await model.startStage(stage, topic: String(repeating: "a", count: 121))
        #expect(model.stageError == StageInstance.ValidationFailure.topicTooLong.message)
        #expect(model.stageInstances[stage] == nil)
        #expect(try await mock.stageInstance(channel: stage) == nil, "the service was never reached")
    }
}
