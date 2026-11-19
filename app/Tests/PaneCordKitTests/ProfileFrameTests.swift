import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

/// The catalog decoration around a profile card. The core validates the layer kinds and orders
/// them; these tests cover the projection into the app model and the cache in front of it.
@MainActor
@Suite struct ProfileFrameTests {
    private func layer(_ id: UInt64, _ kind: FrameLayerKindView, front: Bool,
                       _ anchor: FrameAnchorView, responsive: Bool = false) -> FrameLayerView {
        FrameLayerView(id: id, kind: kind, front: front, anchor: anchor, responsive: responsive)
    }

    @Test func aValidViewBecomesAFrame() {
        let view = ProfileFrameView(
            sku: 30, label: "Gilded", innerWidth: 1200,
            overflowTop: 40, overflowBottom: 24, overflowHorizontal: 12,
            layers: [
                layer(1, .staple, front: true, .top),
                layer(2, .rail, front: false, .bottom, responsive: true),
                layer(3, .border, front: true, .center),
            ])
        let frame = CoreDiscordClient.profileFrame(view)
        #expect(frame?.sku == 30)
        #expect(frame?.label == "Gilded")
        #expect(frame?.innerWidth == 1200)
        #expect(frame?.layers.count == 3)
        #expect(frame?.layers[0].kind == .staple)
        #expect(frame?.layers[0].isFront == true)
        #expect(frame?.layers[0].anchor == .top)
        #expect(frame?.layers[1].kind == .rail)
        #expect(frame?.layers[1].isFront == false)
        #expect(frame?.layers[1].isResponsive == true)
        #expect(frame?.layers[2].kind == .border)
        #expect(frame?.layers[2].anchor == .center)
    }

    @Test func frontAndBackLayersAreSplitInCatalogOrder() {
        let view = ProfileFrameView(
            sku: 30, label: "", innerWidth: 1200,
            overflowTop: 0, overflowBottom: 0, overflowHorizontal: 0,
            layers: [
                layer(1, .rail, front: false, .center),
                layer(2, .staple, front: true, .top),
                layer(3, .border, front: false, .center),
            ])
        let frame = CoreDiscordClient.profileFrame(view)
        #expect(frame?.backLayers.map(\.id) == [1, 3])
        #expect(frame?.frontLayers.map(\.id) == [2])
    }

    @Test func aLayerWithNoIdIsDropped() {
        let view = ProfileFrameView(
            sku: 30, label: "", innerWidth: 1200,
            overflowTop: 0, overflowBottom: 0, overflowHorizontal: 0,
            layers: [layer(0, .rail, front: true, .center), layer(4, .rail, front: true, .center)])
        let frame = CoreDiscordClient.profileFrame(view)
        #expect(frame?.layers.map(\.id) == [4])
    }

    @Test func aFrameWithNoUsableLayerIsNil() {
        let empty = ProfileFrameView(sku: 30, label: "", innerWidth: 1200,
                                     overflowTop: 0, overflowBottom: 0, overflowHorizontal: 0,
                                     layers: [])
        #expect(CoreDiscordClient.profileFrame(empty) == nil)
        #expect(CoreDiscordClient.profileFrame(nil) == nil)
    }

    @Test func overflowScalesWithTheCardWidth() {
        let frame = ProfileFrame(sku: 30, innerWidth: 1200,
                                 overflowTop: 40, overflowBottom: 24, overflowHorizontal: 12)
        let half = frame.overflow(forWidth: 600)
        #expect(Double(half.top) == 20)
        #expect(Double(half.bottom) == 12)
        #expect(Double(half.side) == 6)
        // The authored width reproduces the catalog numbers unchanged.
        let full = frame.overflow(forWidth: 1200)
        #expect(Double(full.top) == 40)
        #expect(Double(full.side) == 12)
        // A zero width cannot divide by zero.
        let zero = frame.overflow(forWidth: 0)
        #expect(Double(zero.top) == 0)
    }

    @Test func aMissingSkuLoadsNothing() async {
        let model = AppModel(service: MockDiscordClient())
        #expect(await model.loadProfileFrame(nil) == nil)
        #expect(await model.loadProfileFrame(0) == nil)
    }

    @Test func aLoadedFrameIsCached() async {
        let service = MockDiscordClient()
        await service.setProfileFrame(ProfileFrame(sku: 30, label: "Gilded", layers: [
            ProfileFrameLayer(id: 1, kind: .staple, isFront: true, anchor: .top),
        ]), sku: 30)
        let model = AppModel(service: service)
        let first = await model.loadProfileFrame(30)
        #expect(first?.sku == 30)
        #expect(await model.loadProfileFrame(30) == first)
        #expect(await service.requestedProfileFrames() == [30])
    }

    @Test func aFailedLoadIsNotCached() async {
        let service = MockDiscordClient()
        await service.setProfileFrameFailure(30, failing: true)
        let model = AppModel(service: service)
        #expect(await model.loadProfileFrame(30) == nil)
        await service.setProfileFrameFailure(30, failing: false)
        await service.setProfileFrame(ProfileFrame(sku: 30, layers: [
            ProfileFrameLayer(id: 1, kind: .rail, isFront: false),
        ]), sku: 30)
        #expect(await model.loadProfileFrame(30)?.sku == 30)
        #expect(await service.requestedProfileFrames() == [30, 30])
    }
}
