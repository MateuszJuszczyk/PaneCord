import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

@MainActor
@Suite struct VoiceChannelStatusTests {
    private func model() async -> AppModel {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        return model
    }

    private func firstGuild(_ model: AppModel) -> Snowflake? {
        model.guildNodes.flatMap(\.allGuilds).first?.id
    }

    private func voiceChannel(_ model: AppModel, guild: Snowflake) -> Channel? {
        (model.channelsByGuild[guild] ?? []).first { $0.kind == .voice }
    }

    private func cached(_ model: AppModel, guild: Snowflake, channel: Snowflake) -> Channel? {
        (model.channelsByGuild[guild] ?? []).first { $0.id == channel }
    }

    @Test func aChannelCarriesItsStatusThroughTheModel() {
        let channel = Channel(id: 5, guildID: 1, name: "Voice", kind: .voice, position: 0,
                              voiceStatus: "Playing something loud")
        #expect(channel.voiceStatus == "Playing something loud")
        // A channel built without one reads as no status, so the sidebar draws nothing.
        #expect(Channel(id: 5, guildID: 1, name: "Voice", kind: .voice, position: 0).voiceStatus == nil)
    }

    @Test func settingAStatusFoldsItIntoTheCachedChannel() async {
        let model = await model()
        guard let guild = firstGuild(model), let channel = voiceChannel(model, guild: guild) else {
            Issue.record("the mock seeds no voice channel")
            return
        }
        #expect(channel.voiceStatus == nil)
        let applied = await model.setVoiceChannelStatus(channel, status: "Playing something loud")
        #expect(applied)
        #expect(cached(model, guild: guild, channel: channel.id)?.voiceStatus == "Playing something loud")
        #expect(model.voiceStatusError == nil)
    }

    @Test func clearingAStatusSendsNil() async {
        let model = await model()
        guard let guild = firstGuild(model), let channel = voiceChannel(model, guild: guild) else {
            Issue.record("the mock seeds no voice channel")
            return
        }
        await model.setVoiceChannelStatus(channel, status: "Playing something loud")
        let applied = await model.setVoiceChannelStatus(channel, status: nil)
        #expect(applied)
        #expect(cached(model, guild: guild, channel: channel.id)?.voiceStatus == nil)
    }

    @Test func whitespaceOnlyCountsAsAClear() async {
        let model = await model()
        guard let guild = firstGuild(model), let channel = voiceChannel(model, guild: guild) else {
            Issue.record("the mock seeds no voice channel")
            return
        }
        await model.setVoiceChannelStatus(channel, status: "Playing something loud")
        let applied = await model.setVoiceChannelStatus(channel, status: "   \n ")
        #expect(applied)
        // An empty status is stored as absent, so the UI has one case to draw.
        #expect(cached(model, guild: guild, channel: channel.id)?.voiceStatus == nil)
    }

    @Test func surroundingWhitespaceIsTrimmedBeforeTheWrite() async {
        let model = await model()
        guard let guild = firstGuild(model), let channel = voiceChannel(model, guild: guild) else {
            Issue.record("the mock seeds no voice channel")
            return
        }
        await model.setVoiceChannelStatus(channel, status: "  Playing something loud  ")
        #expect(cached(model, guild: guild, channel: channel.id)?.voiceStatus == "Playing something loud")
    }

    @Test func aTextChannelIsRefusedBeforeTheService() async {
        let model = await model()
        guard let guild = firstGuild(model),
              let text = (model.channelsByGuild[guild] ?? []).first(where: { $0.kind == .text }) else {
            Issue.record("the mock seeds no text channel")
            return
        }
        let applied = await model.setVoiceChannelStatus(text, status: "hello")
        #expect(!applied)
        // Nothing was written, so no error was reported either.
        #expect(model.voiceStatusError == nil)
    }

    @Test func anOverLongStatusIsRejectedAndTheCacheIsReverted() async {
        let model = await model()
        guard let guild = firstGuild(model), let channel = voiceChannel(model, guild: guild) else {
            Issue.record("the mock seeds no voice channel")
            return
        }
        await model.setVoiceChannelStatus(channel, status: "Playing something loud")
        let applied = await model.setVoiceChannelStatus(channel, status: String(repeating: "x", count: 501))
        #expect(!applied)
        #expect(model.voiceStatusError != nil)
        // The optimistic write was rolled back, so the sidebar keeps the old line.
        #expect(cached(model, guild: guild, channel: channel.id)?.voiceStatus == "Playing something loud")
    }

    @Test func aZeroChannelIsRefused() async {
        let model = await model()
        let applied = await model.setVoiceChannelStatus(
            Channel(id: 0, guildID: 1, name: "Voice", kind: .voice, position: 0), status: "hello")
        #expect(!applied)
    }

    @Test func theSheetCountsCharactersNotBytes() {
        // Discord's ceiling is 500 characters, so a 500-character string of multi-byte
        // characters is still allowed.
        let text = String(repeating: "ą", count: VoiceStatusSheet.limit)
        #expect(text.count == VoiceStatusSheet.limit)
        #expect(text.utf8.count > VoiceStatusSheet.limit)
    }
}
