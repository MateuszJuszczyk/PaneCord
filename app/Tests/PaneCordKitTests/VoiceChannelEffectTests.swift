import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

@MainActor @Suite struct VoiceChannelEffectTests {
    private func model() async -> (AppModel, MockDiscordClient) {
        let service = MockDiscordClient(messagesPerChannel: 1)
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        return (model, service)
    }

    @Test func theNewestBurstPerChannelIsKept() async {
        let (model, _) = await model()
        #expect(model.voiceChannelEffects.isEmpty)
        let first = VoiceChannelEffect(channelID: 20, userID: 2, emojiName: "🎉")
        model.receiveVoiceChannelEffect(first)
        #expect(model.voiceChannelEffects[20]?.id == first.id)
        let second = VoiceChannelEffect(channelID: 20, userID: 3, emojiName: "🔥")
        model.receiveVoiceChannelEffect(second)
        #expect(model.voiceChannelEffects[20]?.id == second.id)
        // Another channel keeps its own burst.
        let other = VoiceChannelEffect(channelID: 21, userID: 2, emojiName: "👏")
        model.receiveVoiceChannelEffect(other)
        #expect(model.voiceChannelEffects[21]?.id == other.id)
        #expect(model.voiceChannelEffects[20]?.id == second.id)
    }

    @Test func aBurstWithoutAChannelIsIgnored() async {
        let (model, _) = await model()
        model.receiveVoiceChannelEffect(VoiceChannelEffect(channelID: 0, userID: 2, emojiName: "🎉"))
        #expect(model.voiceChannelEffects.isEmpty)
    }

    @Test func aCustomEmojiDrawsFromItsIdAndAUnicodeOneFromItsName() {
        let custom = VoiceChannelEffect(channelID: 20, userID: 2, emojiID: 9, emojiName: "party")
        #expect(custom.isCustom)
        #expect(custom.display == "party")
        let unicode = VoiceChannelEffect(channelID: 20, userID: 2, emojiName: "🎉")
        #expect(!unicode.isCustom)
        #expect(unicode.display == "🎉")
    }

    @Test func theCoreProjectionKeepsEveryField() {
        let effect = CoreDiscordClient.voiceChannelEffect(
            VoiceChannelEffectView(channel: 20, user: 2, emojiId: nil, emojiName: "🎉",
                                   animationType: 1, animationId: 3, soundId: 7, soundVolume: 0.5))
        #expect(effect.channelID == 20)
        #expect(effect.userID == 2)
        #expect(effect.emojiID == nil)
        #expect(effect.emojiName == "🎉")
        #expect(effect.animationType == 1)
        #expect(effect.animationID == 3)
        #expect(effect.soundID == 7)
        #expect(effect.soundVolume == 0.5)
    }

    @Test func thePaletteCyclesItsAnimationVariants() {
        #expect(VoiceEffectPalette.emoji.count == 6)
        #expect(VoiceEffectPalette.animationID(for: 0) == 0)
        #expect(VoiceEffectPalette.animationID(for: 4) == 4)
        // Discord has five variants, so the sixth send wraps to the first.
        #expect(VoiceEffectPalette.animationID(for: 5) == 0)
    }

    @Test func sendingWithoutAConnectedChannelDoesNothing() async {
        let (model, service) = await model()
        await model.sendVoiceChannelEffect("🎉")
        #expect(await service.sentVoiceEffects.isEmpty)
        #expect(model.voiceEffectError == nil)
    }
}
