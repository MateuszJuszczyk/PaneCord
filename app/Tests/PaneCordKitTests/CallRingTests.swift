import Foundation
import Testing
@testable import PaneCordKit

@MainActor
@Suite struct CallRingTests {
    private func model(_ service: MockDiscordClient = MockDiscordClient()) async -> AppModel {
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        return model
    }

    @Test func ringingADirectMessageNamesTheRecipient() async throws {
        let service = MockDiscordClient()
        let model = await self.model(service)
        let dm = try #require(model.privateChannels.first { !$0.isGroup })
        let recipient = try #require(dm.recipients.first?.id)
        await model.ringCall(dm.id, recipient: recipient)
        #expect(model.isRinging(dm.id))
        #expect(model.ringError == nil)
        let rings = await service.rings
        #expect(rings.count == 1)
        #expect(rings[0].channel == dm.id)
        #expect(rings[0].recipient == recipient)
    }

    @Test func ringingAGroupConversationNamesNobody() async throws {
        let service = MockDiscordClient()
        let model = await self.model(service)
        let group = try #require(model.privateChannels.first { $0.isGroup })
        await model.ringCall(group.id)
        let rings = await service.rings
        #expect(rings.count == 1)
        #expect(rings[0].recipient == nil, "a group call rings everyone")
    }

    @Test func stoppingARingClearsTheChannel() async throws {
        let service = MockDiscordClient()
        let model = await self.model(service)
        let dm = try #require(model.privateChannels.first)
        await model.ringCall(dm.id)
        #expect(model.isRinging(dm.id))
        await model.stopRinging(dm.id)
        #expect(!model.isRinging(dm.id))
        #expect(await service.rings.isEmpty)
    }

    @Test func aZeroChannelIsIgnored() async throws {
        let service = MockDiscordClient()
        let model = await self.model(service)
        await model.ringCall(0)
        await model.stopRinging(0)
        #expect(model.ringingChannels.isEmpty)
        #expect(await service.rings.isEmpty)
    }

    @Test func aFailedRingIsReportedAndNotRemembered() async throws {
        let model = await self.model()
        // The mock rejects a zero recipient, which is the one failure it can produce.
        await model.ringCall(5, recipient: 0)
        #expect(!model.isRinging(5))
        #expect(model.ringError != nil)
    }

    @Test func stoppingAZeroChannelLeavesTheRingAlone() async throws {
        let model = await self.model()
        await model.ringCall(5, recipient: 9)
        #expect(model.isRinging(5))
        await model.stopRinging(0)
        #expect(model.isRinging(5), "a zero channel is not the ringing one")
    }
}
