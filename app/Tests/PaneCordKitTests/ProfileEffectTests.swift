import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

/// The catalog artwork behind a profile card. The core validates the layer sources and orders
/// them; these tests cover the projection into the app model and the cache in front of it.
@MainActor
@Suite struct ProfileEffectTests {
    private func layer(_ url: String, z: Int32 = 0, width: UInt16 = 0, height: UInt16 = 0) -> EffectLayerView {
        EffectLayerView(url: url, z: z, startMs: 0, durationMs: 0, loopDelayMs: 0,
                        looping: false, x: 0, y: 0, width: width, height: height)
    }

    @Test func aValidViewBecomesAnEffect() {
        let view = ProfileEffectView(sku: 20, layers: [
            layer("https://cdn.discordapp.com/assets/content/back.png", z: 0),
            layer("https://cdn.discordapp.com/assets/content/front.png", z: 1),
        ])
        let effect = CoreDiscordClient.profileEffect(view)
        #expect(effect?.sku == 20)
        #expect(effect?.layers.count == 2)
        #expect(effect?.layers.map(\.z) == [0, 1])
        #expect(effect?.layers.first?.url.absoluteString
                == "https://cdn.discordapp.com/assets/content/back.png")
    }

    @Test func aLayerWithoutUsableArtworkIsDropped() {
        let view = ProfileEffectView(sku: 20, layers: [
            layer("https://cdn.discordapp.com/assets/content/back.png"),
            layer("http://cdn.discordapp.com/assets/content/insecure.png"),
            layer("not a url"),
        ])
        let effect = CoreDiscordClient.profileEffect(view)
        #expect(effect?.layers.count == 1)
        #expect(effect?.layers.first?.url.absoluteString
                == "https://cdn.discordapp.com/assets/content/back.png")
    }

    @Test func anEffectWithNoUsableLayerIsNil() {
        let view = ProfileEffectView(sku: 20, layers: [layer("http://example.com/a.png")])
        #expect(CoreDiscordClient.profileEffect(view) == nil)
        #expect(CoreDiscordClient.profileEffect(ProfileEffectView(sku: 20, layers: [])) == nil)
        #expect(CoreDiscordClient.profileEffect(nil) == nil)
    }

    @Test func anOmittedSizeStaysNil() {
        let view = ProfileEffectView(sku: 20, layers: [
            layer("https://cdn.discordapp.com/assets/content/a.png", width: 0, height: 0),
            layer("https://cdn.discordapp.com/assets/content/b.png", width: 120, height: 80),
        ])
        let effect = CoreDiscordClient.profileEffect(view)
        #expect(effect?.layers[0].width == nil)
        #expect(effect?.layers[0].height == nil)
        #expect(effect?.layers[1].width == 120)
        #expect(effect?.layers[1].height == 80)
    }

    @Test func theCanvasIsTheAuthoredOne() {
        #expect(Double(ProfileEffect.canvas.width) == 450)
        #expect(Double(ProfileEffect.canvas.height) == 880)
    }

    @Test func aMissingSkuLoadsNothing() async {
        let model = AppModel(service: MockDiscordClient())
        #expect(await model.loadProfileEffect(nil) == nil)
        #expect(await model.loadProfileEffect(0) == nil)
    }

    @Test func aLoadedEffectIsCached() async {
        let service = MockDiscordClient()
        await service.setProfileEffect(ProfileEffect(sku: 20, layers: [
            ProfileEffectLayer(url: URL(string: "https://cdn.discordapp.com/assets/content/a.png")!, z: 0),
        ]), sku: 20)
        let model = AppModel(service: service)
        let first = await model.loadProfileEffect(20)
        #expect(first?.sku == 20)
        #expect(await model.loadProfileEffect(20) == first)
        #expect(await service.requestedProfileEffects() == [20])
    }

    @Test func aFailedLoadIsNotCached() async {
        let service = MockDiscordClient()
        await service.setProfileEffectFailure(20, failing: true)
        let model = AppModel(service: service)
        #expect(await model.loadProfileEffect(20) == nil)
        await service.setProfileEffectFailure(20, failing: false)
        await service.setProfileEffect(ProfileEffect(sku: 20, layers: [
            ProfileEffectLayer(url: URL(string: "https://cdn.discordapp.com/assets/content/a.png")!, z: 0),
        ]), sku: 20)
        #expect(await model.loadProfileEffect(20)?.sku == 20)
        #expect(await service.requestedProfileEffects() == [20, 20])
    }
}
