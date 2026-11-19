import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

@MainActor
@Suite struct VoiceRegionTests {
    private func model() async -> AppModel {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        return model
    }

    private func firstGuild(_ model: AppModel) -> Snowflake? {
        model.guildNodes.flatMap(\.allGuilds).first?.id
    }

    /// The first voice channel of the first guild, which the mock seeds.
    private func voiceChannel(_ model: AppModel, guild: Snowflake) -> Channel? {
        (model.channelsByGuild[guild] ?? []).first { $0.kind == .voice }
    }

    @Test func labelNamesTheTwoStatesWorthNaming() {
        #expect(VoiceRegion(id: "us-east", name: "US East").label == "US East")
        #expect(VoiceRegion(id: "us-east", name: "US East", isOptimal: true).label
                == "US East · closest")
        #expect(VoiceRegion(id: "rotating", name: "Rotating", isDeprecated: true).label
                == "Rotating · deprecated")
        #expect(VoiceRegion(id: "us-east", name: "US East", isOptimal: true, isDeprecated: true).label
                == "US East · closest · deprecated")
    }

    @Test func labelFallsBackToTheIdWhenTheNameIsEmpty() {
        #expect(VoiceRegion(id: "us-east", name: "").label == "us-east")
    }

    @Test func aDeprecatedRegionStaysSelectable() {
        // A channel may already be pinned to a deprecated region, so the picker keeps it.
        #expect(VoiceRegion(id: "rotating", name: "Rotating", isDeprecated: true).isSelectable)
        #expect(!VoiceRegion(id: "", name: "Broken").isSelectable)
    }

    @Test func readingTheGlobalListCachesIt() async {
        let model = await model()
        await model.loadVoiceRegions()
        #expect(model.voiceRegions.count == 4)
        #expect(model.voiceRegions.first?.id == "us-east")
        #expect(model.voiceRegions.first?.isOptimal == true)
        #expect(model.voiceRegions.contains { $0.isDeprecated })
        #expect(model.voiceRegionError == nil)
    }

    @Test func aGuildSubsetIsPreferredOverTheGlobalList() async {
        let model = await model()
        guard let guild = firstGuild(model) else {
            Issue.record("the mock seeds no guild")
            return
        }
        await model.loadVoiceRegions()
        await model.loadGuildVoiceRegions(for: guild)
        // The first guild restricts its regions to two, so the subset is smaller.
        #expect(model.guildVoiceRegionsByGuild[guild]?.count == 2)
        #expect(model.regions(for: guild).count == 2)
        // A guild with no subset read falls back to the global list.
        #expect(model.regions(for: 999).count == 4)
    }

    @Test func aZeroGuildReportsAnErrorAndReadsNothing() async {
        let model = await model()
        await model.loadGuildVoiceRegions(for: 0)
        #expect(model.voiceRegionError != nil)
        #expect(model.guildVoiceRegionsByGuild.isEmpty)
    }

    @Test func settingARegionFoldsTheAnswerIntoTheCachedChannel() async {
        let model = await model()
        guard let guild = firstGuild(model), let channel = voiceChannel(model, guild: guild) else {
            Issue.record("the mock seeds no voice channel")
            return
        }
        #expect(channel.rtcRegion == nil)
        let applied = await model.setChannelRegion(channel, region: "eu-central")
        #expect(applied)
        let updated = (model.channelsByGuild[guild] ?? []).first { $0.id == channel.id }
        #expect(updated?.rtcRegion == "eu-central")
        #expect(model.voiceRegionError == nil)
    }

    @Test func clearingARegionSendsNil() async {
        let model = await model()
        guard let guild = firstGuild(model), let channel = voiceChannel(model, guild: guild) else {
            Issue.record("the mock seeds no voice channel")
            return
        }
        await model.setChannelRegion(channel, region: "eu-central")
        let applied = await model.setChannelRegion(channel, region: nil)
        #expect(applied)
        let updated = (model.channelsByGuild[guild] ?? []).first { $0.id == channel.id }
        #expect(updated?.rtcRegion == nil)
    }

    @Test func aTextChannelIsRefusedBeforeTheService() async {
        let model = await model()
        guard let guild = firstGuild(model),
              let text = (model.channelsByGuild[guild] ?? []).first(where: { $0.kind == .text }) else {
            Issue.record("the mock seeds no text channel")
            return
        }
        let applied = await model.setChannelRegion(text, region: "eu-central")
        #expect(!applied)
        // Nothing was written, so no error was reported either.
        #expect(model.voiceRegionError == nil)
    }

    @Test func anUnknownRegionIsRejectedByTheService() async {
        let model = await model()
        guard let guild = firstGuild(model), let channel = voiceChannel(model, guild: guild) else {
            Issue.record("the mock seeds no voice channel")
            return
        }
        let applied = await model.setChannelRegion(channel, region: "not-a-region")
        #expect(!applied)
        #expect(model.voiceRegionError != nil)
    }

    @Test func theCoreClientMapsEveryRegionField() {
        let view = VoiceRegionView(id: "us-east", name: "US East", optimal: true,
                                   deprecated: false, custom: true, primary: true)
        let region = CoreDiscordClient.voiceRegion(view)
        #expect(region.id == "us-east")
        #expect(region.name == "US East")
        #expect(region.isOptimal)
        #expect(!region.isDeprecated)
        #expect(region.isCustom)
        #expect(region.isPrimary)
    }

    @Test func aChannelCarriesItsRegionThroughTheProjection() {
        let channel = Channel(id: 5, guildID: 1, name: "Voice", kind: .voice, position: 0,
                              rtcRegion: "us-east")
        #expect(channel.rtcRegion == "us-east")
        // A channel built without one reads as automatic.
        #expect(Channel(id: 5, guildID: 1, name: "Voice", kind: .voice, position: 0).rtcRegion == nil)
    }

    // MARK: - Creating a channel with a region

    @Test func creatingAVoiceChannelCarriesTheRegion() async {
        let model = await model()
        guard let guild = firstGuild(model) else {
            Issue.record("the mock seeds no guild")
            return
        }
        let created = await model.createChannel(guild: guild, name: "Studio", kind: .voice,
                                                parent: nil, topic: nil, region: "eu-central")
        #expect(created?.rtcRegion == "eu-central")
        #expect(created?.kind == .voice)
    }

    @Test func creatingAStageChannelIsAllowedAndCarriesTheRegion() async {
        let model = await model()
        guard let guild = firstGuild(model) else {
            Issue.record("the mock seeds no guild")
            return
        }
        let created = await model.createChannel(guild: guild, name: "Town hall", kind: .stage,
                                                parent: nil, topic: nil, region: "us-east")
        #expect(created?.kind == .stage)
        #expect(created?.rtcRegion == "us-east")
    }

    @Test func creatingATextChannelDropsTheRegion() async {
        let model = await model()
        guard let guild = firstGuild(model) else {
            Issue.record("the mock seeds no guild")
            return
        }
        // The core refuses a region on a text channel, so the mock drops it rather than
        // storing one the real route would reject.
        let created = await model.createChannel(guild: guild, name: "Notes", kind: .text,
                                                parent: nil, topic: "hello", region: "eu-central")
        #expect(created?.rtcRegion == nil)
        #expect(created?.topic == "hello")
    }

    @Test func creatingAChannelWithoutARegionLeavesItAutomatic() async {
        let model = await model()
        guard let guild = firstGuild(model) else {
            Issue.record("the mock seeds no guild")
            return
        }
        let created = await model.createChannel(guild: guild, name: "Lounge", kind: .voice,
                                                parent: nil, topic: nil)
        #expect(created?.rtcRegion == nil)
    }
}
