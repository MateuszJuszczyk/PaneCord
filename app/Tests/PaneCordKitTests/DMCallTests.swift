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

    @Test func onlyACallRingingThisAccountIsIncoming() async throws {
        let (model, service, dm) = await model()
        try #require(dm.id != 0)
        let me = try #require(model.currentUser?.id)
        #expect(model.incomingCall == nil)
        #expect(model.incomingCallChannel == nil)
        // Ringing somebody else is not an incoming call for this account.
        await service.mockSetDMCall(DiscordCall(channelID: dm.id, ringing: [me + 1]))
        await model.refreshDMCalls()
        #expect(model.incomingCall == nil)
        await service.mockSetDMCall(DiscordCall(channelID: dm.id, ringing: [me]))
        await model.refreshDMCalls()
        #expect(model.incomingCall?.channelID == dm.id)
        #expect(model.incomingCallChannel?.id == dm.id)
    }

    @Test func anUnavailableCallNeverPrompts() async throws {
        let (model, service, dm) = await model()
        try #require(dm.id != 0)
        let me = try #require(model.currentUser?.id)
        await service.mockSetDMCall(DiscordCall(channelID: dm.id, ringing: [me], unavailable: true))
        await model.refreshDMCalls()
        #expect(model.incomingCall == nil)
    }

    @Test func decliningACallStopsTheLocalRing() async throws {
        let (model, service, dm) = await model()
        try #require(dm.id != 0)
        let me = try #require(model.currentUser?.id)
        await service.mockSetDMCall(DiscordCall(channelID: dm.id, ringing: [me]))
        await model.refreshDMCalls()
        #expect(model.incomingCall != nil)
        await model.declineCall(dm.id)
        #expect(!model.isRinging(dm.id))
        #expect(model.ringError == nil)
    }

    @Test func answeringACallStopsTheRingToo() async throws {
        let (model, service, dm) = await model()
        try #require(dm.id != 0)
        let me = try #require(model.currentUser?.id)
        await service.mockSetDMCall(DiscordCall(channelID: dm.id, ringing: [me]))
        await model.refreshDMCalls()
        await model.answerCall(dm.id)
        #expect(!model.isRinging(dm.id))
        #expect(model.ringError == nil)
    }

    @Test func aZeroChannelIsIgnored() async {
        let (model, _, _) = await model()
        await model.answerCall(0)
        await model.declineCall(0)
        model.joinCall(0)
        #expect(model.ringError == nil)
        #expect(!model.isRinging(0))
    }
}
