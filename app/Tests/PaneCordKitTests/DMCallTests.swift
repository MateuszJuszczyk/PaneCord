import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

@MainActor @Suite struct DMCallTests {
    private func model() async -> (AppModel, MockDiscordClient, PrivateChannel) {
        let service = MockDiscordClient(messagesPerChannel: 1)
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let dm = model.acceptedPrivateChannels.first { !$0.isGroup }
        return (model, service, dm ?? PrivateChannel(id: 0, recipients: []))
    }

    @Test func aCallAppearsInTheModelAndClearsWhenItEnds() async throws {
        let (model, service, dm) = await model()
        try #require(dm.id != 0)
        #expect(model.dmCall(channel: dm.id) == nil)
        await service.mockSetDMCall(DiscordCall(channelID: dm.id, ringing: [7]))
        await model.refreshDMCalls()
        let call = try #require(model.dmCall(channel: dm.id))
        #expect(call.ringing == [7])
        #expect(call.isRinging(7))
        #expect(!call.isRinging(8))
        #expect(!call.unavailable)
        await service.mockClearDMCall(channel: dm.id)
        await model.refreshDMCalls()
        #expect(model.dmCall(channel: dm.id) == nil)
    }

    @Test func callsAreOrderedByChannelAndCarryTheUnavailableFlag() async throws {
        let (model, service, dm) = await model()
        try #require(dm.id != 0)
        await service.mockSetDMCall(DiscordCall(channelID: dm.id, unavailable: true))
        await model.refreshDMCalls()
        #expect(model.dmCalls.map(\.channelID) == [dm.id])
        #expect(model.dmCalls[0].unavailable)
        #expect(model.dmCalls[0].ringing.isEmpty)
    }

    @Test func theRowSubtitleNamesTheCallState() {
        #expect(DirectMessageList.callSubtitle(DiscordCall(channelID: 1, ringing: [7]))
                == LocalizedString.string("sidebar.dm.callIncoming"))
        #expect(DirectMessageList.callSubtitle(DiscordCall(channelID: 1))
                == LocalizedString.string("sidebar.dm.callActive"))
        #expect(DirectMessageList.callSubtitle(DiscordCall(channelID: 1, ringing: [7], unavailable: true))
                == LocalizedString.string("sidebar.dm.callUnavailable"))
    }

    @Test func theCoreProjectionKeepsTheRingingList() {
        let call = CoreDiscordClient.call(CallView(channelId: 20, ringing: [7, 8], unavailable: false))
        #expect(call.channelID == 20)
        #expect(call.ringing == [7, 8])
        #expect(!call.unavailable)
    }
}
