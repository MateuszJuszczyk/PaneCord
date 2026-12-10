import CoreGraphics
import Foundation

/// The largest picture a Go Live stream is encoded at. A preset is an upper bound: a smaller
/// source keeps its own size and is never upscaled.
enum ScreenShareResolution: String, CaseIterable, Codable, Sendable, Identifiable {
    case p720, p1080, p1440, source

    var id: String { rawValue }

    /// The bounding box. Source is the native size, limited to 4K.
    var bound: (width: Int, height: Int) {
        switch self {
        case .p720: (1280, 720)
        case .p1080: (1920, 1080)
        case .p1440: (2560, 1440)
        case .source: (3840, 2160)
        }
    }

    var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

/// A resolution and frame rate pair the Go Live picker offers.
struct ScreenShareQuality: Hashable, Codable, Sendable {
    var resolution: ScreenShareResolution
    var frameRate: Int

    static let frameRates = [15, 30, 60]
    /// What every account may stream: 720p at 30 fps.
    static let standard = ScreenShareQuality(resolution: .p720, frameRate: 30)
    static let all = ScreenShareResolution.allCases.flatMap { resolution in
        frameRates.map { ScreenShareQuality(resolution: resolution, frameRate: $0) }
    }

    /// The encoded size for a source of `sourceSize` pixels: the source's aspect ratio fitted
    /// inside the bound, never enlarged, in even pixels. Without a known size the bound is used
    /// and the capture letterboxes into it.
    func size(sourceSize: CGSize?) -> (width: Int, height: Int) {
        let bound = resolution.bound
        guard let sourceSize, sourceSize.width >= 2, sourceSize.height >= 2 else {
            return resolution == .source ? ScreenShareResolution.p1080.bound : bound
        }
        let scale = min(1, Double(bound.width) / sourceSize.width, Double(bound.height) / sourceSize.height)
        let even = { (value: Double) in max(2, Int(value) & ~1) }
        return (even(sourceSize.width * scale), even(sourceSize.height * scale))
    }

    /// Target bitrate: 4 Mbps up to 720p, 8 up to 1080p, 12 up to 1440p and 16 above, doubled
    /// at 60 fps and capped at 16 Mbps.
    static func bitrate(width: Int, height: Int, frameRate: Int) -> Int {
        let pixels = width * height
        let base = switch pixels {
        case ...(1280 * 720): 4_000_000
        case ...(1920 * 1080): 8_000_000
        case ...(2560 * 1440): 12_000_000
        default: 16_000_000
        }
        return min(16_000_000, frameRate >= 60 ? base * 2 : base)
    }

    func encoderConfiguration(sourceSize: CGSize?) -> VideoEncoderConfiguration {
        let size = size(sourceSize: sourceSize)
        return VideoEncoderConfiguration(width: size.width,
                                         height: size.height,
                                         frameRate: frameRate,
                                         bitrate: Self.bitrate(width: size.width, height: size.height,
                                                               frameRate: frameRate),
                                         keyframeInterval: frameRate * 2)
    }

    var title: String {
        resolution == .source
            ? LocalizedString.string("voice.screen.quality.source")
            : LocalizedString.string("voice.screen.quality.lines", resolution.bound.height)
    }

    static let defaultsKey = "PaneCord.screenShareQuality"

    static func load(from defaults: UserDefaults = .standard) -> ScreenShareQuality {
        guard let data = defaults.data(forKey: defaultsKey),
              let value = try? JSONDecoder().decode(ScreenShareQuality.self, from: data),
              frameRates.contains(value.frameRate) else { return .standard }
        return value
    }

    func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}

/// Which Go Live qualities Discord accepts from this account in this call. This is the one place
/// the rule lives.
///
/// Without Nitro: 720p at up to 30 fps. Server boosts raise that for everyone in the server:
/// level 1 to 720p60, level 2 and 3 to 1080p60. Nitro Basic adds nothing for streaming. Nitro
/// Classic allows 1080p60; Nitro allows every preset including Source.
enum ScreenShareQualityPolicy {
    /// Offers every preset regardless of the account while a plugin (FakeNitro) unlocks stream
    /// quality. Off unless such a plugin is enabled; tests replace it.
    @MainActor static var isUnlockedOverride: @MainActor () -> Bool = { PluginHost.shared.isStreamQualityUnlocked }

    @MainActor
    static func allowedPresets(premiumType: Int, guildBoostTier: Int) -> [ScreenShareQuality] {
        if isUnlockedOverride() { return ScreenShareQuality.all }
        let limit = ceiling(premiumType: premiumType, guildBoostTier: guildBoostTier)
        return ScreenShareQuality.all.filter {
            $0.resolution.rank <= limit.resolution.rank && $0.frameRate <= limit.frameRate
        }
    }

    /// The best quality the account and server unlock.
    static func ceiling(premiumType: Int, guildBoostTier: Int) -> ScreenShareQuality {
        if premiumType == 2 { return ScreenShareQuality(resolution: .source, frameRate: 60) }
        var best = ScreenShareQuality.standard
        if premiumType == 1 || guildBoostTier >= 2 {
            best = ScreenShareQuality(resolution: .p1080, frameRate: 60)
        } else if guildBoostTier == 1 {
            best = ScreenShareQuality(resolution: .p720, frameRate: 60)
        }
        return best
    }

    /// The saved choice if it is still allowed, else the best allowed preset not above it.
    static func resolve(_ preferred: ScreenShareQuality, allowed: [ScreenShareQuality]) -> ScreenShareQuality {
        if allowed.contains(preferred) { return preferred }
        let fallback = allowed.filter {
            $0.resolution.rank <= preferred.resolution.rank && $0.frameRate <= preferred.frameRate
        }
        return fallback.max { ($0.resolution.rank, $0.frameRate) < ($1.resolution.rank, $1.frameRate) }
            ?? allowed.first ?? .standard
    }
}

/// The native pixel size of a display source, used by the Source preset. Windows have no
/// reliable size before capture starts, so they return nil.
enum ScreenSourceSize {
    static func pixels(of source: ScreenSource) -> CGSize? {
        guard source.kind == .display, let id = CGDirectDisplayID(source.id),
              let mode = CGDisplayCopyDisplayMode(id) else { return nil }
        return CGSize(width: mode.pixelWidth, height: mode.pixelHeight)
    }
}
