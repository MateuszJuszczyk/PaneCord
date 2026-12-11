import CoreGraphics
import Foundation
import Testing
@testable import PaneCordKit

@Suite @MainActor struct ScreenShareQualityTests {
    private func allowed(premium: Int = 0, boost: Int = 0) -> [ScreenShareQuality] {
        ScreenShareQualityPolicy.allowedPresets(premiumType: premium, guildBoostTier: boost)
    }

    @Test func freeAccountStreams720pAt30() {
        let presets = allowed()
        #expect(presets.contains(.standard))
        #expect(presets.allSatisfy { $0.resolution == .p720 && $0.frameRate <= 30 })
    }

    @Test func serverBoostsAndNitroRaiseTheCeiling() {
        #expect(allowed(boost: 1).contains(ScreenShareQuality(resolution: .p720, frameRate: 60)))
        #expect(!allowed(boost: 1).contains(ScreenShareQuality(resolution: .p1080, frameRate: 15)))
        #expect(allowed(boost: 2).contains(ScreenShareQuality(resolution: .p1080, frameRate: 60)))
        #expect(!allowed(boost: 3).contains(ScreenShareQuality(resolution: .p1440, frameRate: 30)))
        #expect(allowed(premium: 1).contains(ScreenShareQuality(resolution: .p1080, frameRate: 60)))
        #expect(allowed(premium: 3) == allowed())
        #expect(allowed(premium: 2) == ScreenShareQuality.all)
    }

    @Test func pluginUnlockCannotWidenTheOfferedPresets() {
        // No plugin state is consulted any more: a free account gets exactly
        // the standard ceiling, whatever an add-on declares.
        #expect(allowed() == ScreenShareQuality.all.filter {
            $0.resolution == .p720 && $0.frameRate <= 30
        })
        #expect(!allowed().contains(ScreenShareQuality(resolution: .source, frameRate: 60)))
    }

    @Test func aSavedChoiceFallsBackToTheBestAllowedOne() {
        let free = allowed()
        let wanted = ScreenShareQuality(resolution: .p1440, frameRate: 60)
        #expect(ScreenShareQualityPolicy.resolve(wanted, allowed: free) == ScreenShareQuality(resolution: .p720, frameRate: 30))
        #expect(ScreenShareQualityPolicy.resolve(wanted, allowed: ScreenShareQuality.all) == wanted)
    }

    @Test func encodedSizeFitsTheBoundWithoutUpscaling() {
        let fhd = ScreenShareQuality(resolution: .p1080, frameRate: 30)
        let retina = CGSize(width: 3024, height: 1964)
        let fitted = fhd.size(sourceSize: retina)
        #expect(fitted.width <= 1920 && fitted.height <= 1080)
        #expect(fitted.width.isMultiple(of: 2) && fitted.height.isMultiple(of: 2))
        let small = fhd.size(sourceSize: CGSize(width: 1280, height: 720))
        #expect(small == (1280, 720))
        let source = ScreenShareQuality(resolution: .source, frameRate: 30)
        #expect(source.size(sourceSize: CGSize(width: 3840, height: 2160)) == (3840, 2160))
        #expect(source.size(sourceSize: nil) == (1920, 1080))
    }

    @Test func bitrateScalesWithSizeAndRateAndStaysWithinRange() {
        let rates = ScreenShareQuality.all.map {
            ScreenShareQuality.bitrate(width: $0.resolution.bound.width, height: $0.resolution.bound.height,
                                       frameRate: $0.frameRate)
        }
        #expect(rates.min() == 4_000_000)
        #expect(rates.max() == 16_000_000)
        #expect(ScreenShareQuality.bitrate(width: 1920, height: 1080, frameRate: 60)
            > ScreenShareQuality.bitrate(width: 1920, height: 1080, frameRate: 30))
        for preset in ScreenShareQuality.all {
            #expect(preset.encoderConfiguration(sourceSize: nil).isValid)
        }
    }

    @Test func choiceRoundTripsThroughDefaults() throws {
        let suite = "PaneCord.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(ScreenShareQuality.load(from: defaults) == .standard)
        let choice = ScreenShareQuality(resolution: .p1440, frameRate: 60)
        choice.save(to: defaults)
        #expect(ScreenShareQuality.load(from: defaults) == choice)
    }

    @Test func pingQualityBuckets() {
        #expect(VoicePingQuality(milliseconds: nil) == .unknown)
        #expect(VoicePingQuality(milliseconds: 40) == .good)
        #expect(VoicePingQuality(milliseconds: 180) == .fair)
        #expect(VoicePingQuality(milliseconds: 400) == .poor)
    }
}
