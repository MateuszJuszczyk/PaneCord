import Foundation
import Testing

@testable import PaneCordKit

@Suite struct ProfileEffectTimelineTests {
    private func layer(
        start: Int = 0,
        duration: Int = 0,
        loopDelay: Int = 0,
        isLooping: Bool = false
    ) -> ProfileEffectLayer {
        ProfileEffectLayer(
            url: URL(string: "https://cdn.discordapp.com/assets/profile-effects/a/1.png")!,
            z: 0, startMilliseconds: start, durationMilliseconds: duration,
            loopDelayMilliseconds: loopDelay, isLooping: isLooping)
    }

    @Test func aStillLayerIsOnScreenFromItsStart() {
        let timeline = ProfileEffectTimeline(layers: [layer(start: 500)])
        #expect(!timeline.isVisible(0, at: 0))
        #expect(!timeline.isVisible(0, at: 499))
        #expect(timeline.isVisible(0, at: 500))
        #expect(timeline.isVisible(0, at: 1_000_000))
    }

    @Test func aLayerWithADurationStopsAtItsEnd() {
        let timeline = ProfileEffectTimeline(layers: [layer(start: 100, duration: 400)])
        #expect(!timeline.isVisible(0, at: 99))
        #expect(timeline.isVisible(0, at: 100))
        #expect(timeline.isVisible(0, at: 499))
        #expect(!timeline.isVisible(0, at: 500))
        #expect(!timeline.isVisible(0, at: 10_000))
    }

    @Test func aLoopingLayerRepeatsOnItsDurationPlusItsDelay() {
        // 400 on, 100 off: visible 0..<400, 500..<900, 1000..<1400.
        let timeline = ProfileEffectTimeline(
            layers: [layer(duration: 400, loopDelay: 100, isLooping: true)])
        #expect(timeline.isVisible(0, at: 0))
        #expect(timeline.isVisible(0, at: 399))
        #expect(!timeline.isVisible(0, at: 400))
        #expect(!timeline.isVisible(0, at: 499))
        #expect(timeline.isVisible(0, at: 500))
        #expect(timeline.isVisible(0, at: 899))
        #expect(!timeline.isVisible(0, at: 900))
        #expect(timeline.isVisible(0, at: 1_000))
    }

    @Test func aLoopingLayerWithNoDelayNeverBlanks() {
        let timeline = ProfileEffectTimeline(layers: [layer(duration: 300, isLooping: true)])
        for elapsed in stride(from: 0, through: 3_000, by: 7) {
            #expect(timeline.isVisible(0, at: elapsed), "blank at \(elapsed)")
        }
    }

    @Test func aLoopingLayerStartsAtItsOffset() {
        let timeline = ProfileEffectTimeline(
            layers: [layer(start: 250, duration: 100, loopDelay: 50, isLooping: true)])
        #expect(!timeline.isVisible(0, at: 249))
        #expect(timeline.isVisible(0, at: 250))
        #expect(!timeline.isVisible(0, at: 350))
        #expect(timeline.isVisible(0, at: 400))
    }

    @Test func layersAreIndependent() {
        let timeline = ProfileEffectTimeline(layers: [
            layer(start: 0, duration: 100),
            layer(start: 200, duration: 100),
        ])
        #expect(timeline.isVisible(0, at: 50))
        #expect(!timeline.isVisible(1, at: 50))
        #expect(!timeline.isVisible(0, at: 250))
        #expect(timeline.isVisible(1, at: 250))
    }

    @Test func anIndexOutsideTheEffectIsNeverVisible() {
        let timeline = ProfileEffectTimeline(layers: [layer()])
        #expect(!timeline.isVisible(1, at: 0))
        #expect(!timeline.isVisible(-1, at: 0))
        #expect(!ProfileEffectTimeline(layers: []).isVisible(0, at: 0))
    }

    @Test func aNegativeOffsetIsClampedRatherThanInvertingTheWindow() {
        let timeline = ProfileEffectTimeline(
            layers: [layer(start: -500, duration: -100, loopDelay: -50, isLooping: true)])
        #expect(timeline.windows[0] == ProfileEffectTimeline.Window(
            start: 0, duration: 0, loopDelay: 0, isLooping: true))
        #expect(timeline.isVisible(0, at: 0))
    }

    @Test func aStillEffectNeedsNoTimeline() {
        #expect(!ProfileEffectTimeline(layers: [layer(), layer()]).isAnimated)
        #expect(ProfileEffectTimeline(layers: [layer(duration: 1)]).isAnimated)
        #expect(ProfileEffectTimeline(layers: [layer(start: 1)]).isAnimated)
        #expect(!ProfileEffectTimeline(layers: []).isAnimated)
    }
}
