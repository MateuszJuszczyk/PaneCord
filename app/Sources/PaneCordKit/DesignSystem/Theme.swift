import AppKit
import ImageIO
import SwiftUI

// MARK: - Tokens

/// Shared geometry for navigation and reading surfaces (points).
enum LayoutMetrics {
    static let railWidth: CGFloat = 68
    /// The narrowest the sidebar column (rail + list) can be dragged.
    static let sidebarMinWidth: CGFloat = 300
    static let railIcon: CGFloat = 44
    static let sidebarAvatar: CGFloat = 32
    static let sidebarRow: CGFloat = 44
    static let rowRadius: CGFloat = 8
    static let columnInset: CGFloat = 16
    /// The corner of a shape inside another one: their curves run in parallel when the inner
    /// radius is smaller by the inset. With a large inset it stays at half, or it looks square.
    static func innerRadius(_ outer: CGFloat, inset: CGFloat) -> CGFloat { max(outer - inset, outer / 2) }
    /// Cards in a message or a sheet, and what lies in them at their usual inset of 12.
    static let cardRadius: CGFloat = 16
    static let control: CGFloat = 32
    /// The sidebar user panel and the chat composer form one line across the window:
    /// same single-line height, same distance from the window's bottom edge.
    static let bottomBarHeight: CGFloat = 48
    static let bottomBarInset: CGFloat = 8
    /// Constant space kept above the composer for the typing indicator, so it can fade in
    /// and out without moving the message list.
    static let typingIndicatorHeight: CGFloat = 24
}


public enum AppIcon {
    /// Loads the bundled application icon, falling back to `PaneCordKit`'s resource bundle
    /// so unbundled runs and Dock refreshes show the current artwork.
    public static func image() -> NSImage? { url.flatMap { NSImage(contentsOf: $0) } }

    /// The icon to set on the running app, which keeps it for good. The Dock shows it at up to 256
    /// pixels, and drawn from the full one of 1024 it takes 8 MB.
    public static func dockImage() -> NSImage? {
        guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        for index in 0..<CGImageSourceGetCount(source) {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            guard properties?[kCGImagePropertyPixelWidth] as? Int == 512, let picture = CGImageSourceCreateImageAtIndex(source, index, nil) else { continue }
            // Unlike the one `NSImage(cgImage:size:)` makes, this one has its size on every screen.
            let drawn = NSBitmapImageRep(cgImage: picture)
            drawn.size = NSSize(width: 256, height: 256)
            let icon = NSImage(size: drawn.size)
            icon.addRepresentation(drawn)
            return icon
        }
        return image()
    }

    private static var url: URL? {
        Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
            ?? Bundle.module.url(forResource: "AppIcon", withExtension: "icns")
    }
}

public extension AccentChoice {
    /// Foreground accent color; monochrome uses the adaptive primary label color.
    var color: Color {
        switch self {
        case .monochrome: .primary
        case .custom(let rgb): Self.readable(rgb & 0xFF_FF_FF)
        }
    }

    nonisolated(unsafe) private static var readableColors: [UInt32: Color] = [:]
    private static let readableLock = NSLock()
    /// The accent, darkened in light mode until it reads on white at 4.6:1.
    static func readable(_ rgb: UInt32) -> Color {
        readableLock.withLock {
            if let known = readableColors[rgb] { return known }
            var parts = [16, 8, 0].map { Double((rgb >> UInt32($0)) & 0xFF) }
            func value() -> UInt32 { parts.reduce(0) { $0 << 8 | UInt32($1) } }
            while 1.05 / ((ThemePalette.luminance(value()) ?? 0) + 0.05) < 4.6 { parts = parts.map { $0 * 0.98 } }
            func color(_ rgb: UInt32) -> NSColor {
                NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
            }
            let light = color(value()), dark = color(rgb)
            let result = Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
            readableColors[rgb] = result
            return result
        }
    }

    /// Subtle background highlight for selected rows and list items.
    var selectionFill: Color {
        switch self {
        case .monochrome: .primary.opacity(0.12)
        case .custom(let rgb): Color(rgb: rgb & 0xFF_FF_FF).opacity(0.22)
        }
    }

    /// Legible foreground drawn on top of a solid `color` fill.
    var contrastingForeground: Color {
        guard case .custom(let rgb) = self else { return .primary }
        let luminance = ThemePalette.luminance(rgb & 0xFF_FF_FF) ?? 0
        // In light mode a bright accent is drawn darker, so what stands on it is white.
        return luminance > 0.42 ? Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .black : .white }) : .white
    }

    /// Neutral graphite tint for system controls (toggles, prominent buttons) when monochrome is active.
    static func monochromeTint(for scheme: ColorScheme) -> Color {
        Color(white: scheme == .dark ? 0.42 : 0.36)
    }

    /// Converts a SwiftUI color picked by the user into a 24-bit sRGB integer.
    static func rgb(from color: Color) -> UInt32? {
        guard let srgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        func byte(_ component: CGFloat) -> UInt32 { UInt32((min(1, max(0, component)) * 255).rounded()) }
        return (byte(srgb.redComponent) << 16) | (byte(srgb.greenComponent) << 8) | byte(srgb.blueComponent)
    }
}

public struct DensityMetrics: Sendable {
    public var avatar: CGFloat
    public var groupSpacing: CGFloat
    public var lineSpacing: CGFloat
    public var rowVertical: CGFloat
    public var sidebarRow: CGFloat

    public init(_ density: Density) {
        switch density {
        case .compact: self = .init(avatar: 32, groupSpacing: 12, lineSpacing: 1, rowVertical: 1, sidebarRow: 28)
        case .cozy: self = .init(avatar: 40, groupSpacing: 16, lineSpacing: 2, rowVertical: 2, sidebarRow: 32)
        case .roomy: self = .init(avatar: 44, groupSpacing: 24, lineSpacing: 4, rowVertical: 4, sidebarRow: 36)
        }
    }
    private init(avatar: CGFloat, groupSpacing: CGFloat, lineSpacing: CGFloat, rowVertical: CGFloat, sidebarRow: CGFloat) {
        self.avatar = avatar; self.groupSpacing = groupSpacing; self.lineSpacing = lineSpacing; self.rowVertical = rowVertical; self.sidebarRow = sidebarRow
    }
}

extension Color {
    init(hue: Double, vivid: Bool = true) {
        self.init(hue: hue, saturation: vivid ? 0.62 : 0.4, brightness: vivid ? 0.86 : 0.7)
    }
    init(rgb: UInt32) {
        self.init(red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
    }

    /// Adjusts a Discord role RGB color so it stays legible against dark or light surfaces
    /// while preserving its hue (Apple HIG contrast & vibrancy).
    static func roleColor(_ rgb: UInt32, for scheme: ColorScheme) -> Color {
        let r = Double((rgb >> 16) & 0xFF) / 255
        let g = Double((rgb >> 8) & 0xFF) / 255
        let b = Double(rgb & 0xFF) / 255
        let lum = relativeLuminance(r: r, g: g, b: b)

        let needsLift = scheme == .dark && lum < 0.24
        let needsDarken = scheme == .light && lum > 0.34
        guard needsLift || needsDarken else { return Color(red: r, green: g, blue: b) }

        let maxC = max(r, g, b), minC = min(r, g, b)
        let delta = maxC - minC
        var h = 0.0
        var s = 0.0
        var l = (maxC + minC) / 2
        if delta > 0.0001 {
            s = delta / (1 - abs(2 * l - 1))
            if maxC == r { h = ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
            else if maxC == g { h = ((b - r) / delta) + 2 }
            else { h = ((r - g) / delta) + 4 }
            h /= 6
            if h < 0 { h += 1 }
        }
        if needsLift {
            // Lift dark blues/maroons/greens to a luminous, crisp value on dark canvases.
            let blueBoost = (h > 0.55 && h < 0.78) ? 0.72 : 0.65
            l = max(l, blueBoost)
            if s > 0.05 { s = min(1, max(s, 0.55)) }
        } else {
            l = min(l, 0.38)
            if s > 0.05 { s = min(1, max(s, 0.50)) }
        }
        let c = (1 - abs(2 * l - 1)) * s
        let x = c * (1 - abs((h * 6).truncatingRemainder(dividingBy: 2) - 1))
        let m = l - c / 2
        let (rr, gg, bb): (Double, Double, Double) = switch Int(h * 6) % 6 {
        case 0: (c, x, 0)
        case 1: (x, c, 0)
        case 2: (0, c, x)
        case 3: (0, x, c)
        case 4: (x, 0, c)
        default: (c, 0, x)
        }
        return Color(red: rr + m, green: gg + m, blue: bb + m)
    }

    private static func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
        func linear(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }
}

extension PresenceStatus {
    var color: Color {
        switch self {
        case .online: Color(nsColor: .systemGreen)
        case .idle: Color(nsColor: .systemYellow)
        case .dnd: Color(nsColor: .systemRed)
        case .offline, .unknown: Color(nsColor: .systemGray)
        }
    }
    var label: String {
        switch self {
        case .online: LocalizedString.string("presence.online")
        case .idle: LocalizedString.string("presence.idle")
        case .dnd: LocalizedString.string("presence.dnd")
        case .offline: LocalizedString.string("presence.offline")
        case .unknown: ""
        }
    }
}

extension ChannelKind {
    var symbol: String {
        switch self {
        case .category: "chevron.down"
        case .text: "number"
        case .announcement: "megaphone"
        case .forum: "bubble.left.and.text.bubble.right"
        case .media: "photo.on.rectangle"
        case .voice: "speaker.wave.2"
        case .stage: "person.wave.2"
        }
    }
}

// MARK: - Window background

/// Window background: a real behind-window material, so the desktop lightly shows through.
/// The sidebar glass samples it directly (most translucent); the chat column adds a mostly
/// neutral reading veil on top (`SurfaceLevel.content`). See Translucency.swift.
public struct WindowBackground: View {
    public var style: BackgroundStyle
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.communityThemePalette) private var palette
    public init(style: BackgroundStyle) { self.style = style }
    public var body: some View {
        ZStack {
            switch style {
            case .system: BehindWindowMaterial(material: BehindWindowMaterial.window(for: scheme))
            case .opaque: Color(nsColor: .windowBackgroundColor)
            }
            if let base = palette?.windowColor(for: scheme, background: style, reduceTransparency: reduceTransparency) {
                base
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
    }
}

/// Hairline that respects Increase Contrast.
struct Hairline: ViewModifier {
    var cornerRadius: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        content.overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(.primary.opacity(contrast == .increased ? 0.45 : 0.08), lineWidth: contrast == .increased ? 1 : 0.5)
        }
    }
}

extension View {
    func hairline(cornerRadius: CGFloat) -> some View { modifier(Hairline(cornerRadius: cornerRadius)) }
}

// MARK: - Avatars & badges

struct AvatarView: View {
    var user: User
    var size: CGFloat
    var showsStatus = false
    /// Optional solid ring behind the status dot. `.clear` (the norm on translucent
    /// surfaces) cuts the ring out of the avatar instead, so the background shows through.
    var statusRing: Color = .clear
    var animatesDecoration = true
    /// Draws the green ring of somebody who is talking in a call.
    var isSpeaking = false

    private var showsDot: Bool { showsStatus && user.status != .unknown }
    private var dotSize: CGFloat { max(9, size * 0.3) }
    private var dotOffset: CGFloat { size * 0.04 }

    /// Discord paints a decoration this much larger than the avatar it surrounds.
    static let decorationScale: CGFloat = 1.2

    /// The decoration to draw, or nil when the user has none or the rental ran out.
    private var decoration: AvatarDecoration? {
        guard let decoration = user.shownDecoration, decoration.isActive() else { return nil }
        return decoration
    }

    var body: some View {
        avatar
            .overlay {
                if let decoration {
                    AvatarDecorationArtwork(decoration: decoration, size: size * Self.decorationScale,
                                            animates: animatesDecoration)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .overlay {
                if isSpeaking {
                    dotCutOut(Circle().strokeBorder(.green, lineWidth: 2).padding(-2))
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if showsDot {
                    StatusDot(status: user.status, size: dotSize, ring: statusRing)
                        .offset(x: dotOffset, y: dotOffset)
                }
            }
            .frame(width: size, height: size)
            .accessibilityLabel(user.displayName)
    }

    /// The cut-out for the status dot needs an offscreen compositing pass; plain avatars
    /// (every chat row) skip it.
    private var avatar: some View {
        dotCutOut(MediaImage(url: user.avatarURL, size: size, initials: user.initials)
            .clipShape(Circle())
            .frame(width: size, height: size))
    }

    @ViewBuilder private func dotCutOut(_ content: some View) -> some View {
        if showsDot {
            content.mask {
                ZStack(alignment: .bottomTrailing) {
                    // Also covers the speaking ring, which lies outside the avatar.
                    Rectangle().padding(-2)
                    Circle()
                        .frame(width: dotSize * 1.32, height: dotSize * 1.32)
                        .offset(x: dotOffset, y: dotOffset)
                        .blendMode(.destinationOut)
                }
                .compositingGroup()
            }
        } else {
            content
        }
    }
}

struct AvatarDecorationArtwork: View {
    let decoration: AvatarDecoration
    let size: CGFloat
    let animates: Bool
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model: AppModel?

    var body: some View {
        let playsAnimation = decoration.isAnimated && animates && !reduceMotion
            && model?.userSettings?.gifAutoPlay != false
        // The CDN's PNG endpoint serves the animation without converting it in passthrough mode.
        let url = playsAnimation && decoration.url.scheme != MediaPipeline.localCosmeticScheme
            ? decoration.url.appending(queryItems: [URLQueryItem(name: "passthrough", value: "true")])
            : decoration.url
        RemoteImage(request: MediaRequest(url: url, maxPixel: min(512, max(16, Int(size * scale))),
                                          animated: playsAnimation),
                    fill: false, placeholder: .clear)
            .frame(width: size, height: size)
    }
}

extension NameStyle {
    /// The colours to paint, or nil when the name keeps its role colour.
    var gradientColors: [Color]? {
        paintsGradient ? colors.map { Color(rgb: $0) } : nil
    }

    /// The one colour a solid style paints, or nil when the name keeps its role colour.
    var solidColor: Color? {
        guard !paintsGradient, let first = colors.first else { return nil }
        return Color(rgb: first)
    }

    /// Native font designs retain the face of the effect across the app's text sizes.
    var fontDesign: Font.Design? {
        switch font {
        case 1, 3, 4, 6, 13, 16: .rounded
        case 2, 5, 9, 10, 12, 15: .serif
        case 8, 14: .monospaced
        default: nil
        }
    }
}

/// A display name painted with the user's Nitro style, falling back to the role colour. The
/// gradient is a foreground style, so it never changes the text's layout.
struct StyledName: View {
    var text: String
    var style: NameStyle?
    var fallback: Color = .primary

    var body: some View {
        let label = Text(text).fontDesign(style?.fontDesign)
        let shadow = effectShadow
        label.foregroundStyle(foreground)
            .shadow(color: shadow.color, radius: shadow.radius, x: shadow.x, y: shadow.y)
    }

    private var foreground: AnyShapeStyle {
        if let colors = style?.gradientColors {
            return AnyShapeStyle(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
        }
        return AnyShapeStyle(style?.solidColor ?? fallback)
    }

    private var effectShadow: (color: Color, radius: CGFloat, x: CGFloat, y: CGFloat) {
        guard let style, let first = style.colors.first else { return (.clear, 0, 0, 0) }
        let color = Color(rgb: first)
        switch style.effect {
        case .neon: return (color.opacity(0.65), 2.5, 0, 0)
        case .glow: return (color.opacity(0.4), 1.5, 0, 0)
        case .toon: return (.black.opacity(0.7), 0.6, 0, 1)
        case .pop: return (Color(rgb: style.colors.dropFirst().first ?? 0).opacity(0.8), 0.3, 1, 1)
        case .gummy: return (.black.opacity(0.5), 0.5, 0, 1)
        case .solid, .gradient, .prism: return (.clear, 0, 0, 0)
        }
    }
}

/// A profile effect drawn behind a card: every layer scaled from the authored 450 x 880 canvas
/// onto the card, painted back to front. The layers are animated artwork, but only their first
/// frame is drawn, so the effect is a still backdrop rather than a playing animation. An image the
/// person picked on this Mac does play: it is one loop, not a layer of a timed sequence.
struct ProfileEffectBackdrop: View {
    var effect: ProfileEffect
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model: AppModel?
    /// When the card appeared, so the timeline starts at the effect's first frame rather than
    /// at an arbitrary point in its loop.
    @State private var started = Date()

    var body: some View {
        let timeline = ProfileEffectTimeline(layers: effect.layers)
        Group {
            if timeline.isAnimated {
                TimelineView(.animation) { context in
                    layers(timeline, elapsed: Int(context.date.timeIntervalSince(started) * 1000))
                }
            } else {
                layers(timeline, elapsed: 0)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Every layer at one moment. A layer outside its window keeps its image loaded and is
    /// drawn transparent, so a loop does not re-fetch the artwork each time it comes back.
    private func layers(_ timeline: ProfileEffectTimeline, elapsed: Int) -> some View {
        GeometryReader { proxy in
            let scale = max(proxy.size.width / ProfileEffect.canvas.width,
                            proxy.size.height / ProfileEffect.canvas.height)
            ZStack(alignment: .topLeading) {
                ForEach(Array(effect.layers.enumerated()), id: \.offset) { index, layer in
                    let width = CGFloat(layer.width ?? Int(ProfileEffect.canvas.width)) * scale
                    let height = CGFloat(layer.height ?? Int(ProfileEffect.canvas.height)) * scale
                    let plays = layer.url.scheme == MediaPipeline.localCosmeticScheme && !reduceMotion
                        && model?.userSettings?.gifAutoPlay != false
                    RemoteImage(
                        request: MediaRequest(
                            url: layer.url,
                            // Smaller frames leave room in the frame budget for a smooth loop.
                            maxPixel: min(plays ? 512 : 1024, max(64, Int(max(width, height) * mediaScale))),
                            animated: plays),
                        fill: true, placeholder: .clear)
                        .frame(width: width, height: height)
                        .offset(x: CGFloat(layer.x) * scale, y: CGFloat(layer.y) * scale)
                        .opacity(timeline.isVisible(index, at: elapsed) ? 1 : 0)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
    }
}

/// A nameplate drawn behind a display name: an optional palette tint across the whole width and
/// the artwork right-aligned at row height. Both are decoration, so neither takes a hit test or
/// reaches VoiceOver.
struct NameplateBackdrop: View {
    var nameplate: Nameplate
    var cornerRadius: CGFloat = 6
    var isHovered = false
    var animates = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model: AppModel?
    @State private var animation: DecodedImage?
    @State private var animationKey: String?
    @State private var measuredHeight: CGFloat = 40

    /// Discord paints the artwork right-aligned at row height with this width-to-height ratio.
    static let aspect: CGFloat = 16.0 / 3.0

    /// The palette tint for the current appearance, or nil when the palette draws none.
    private var tint: Color? {
        guard let colors = nameplate.palette.colors else { return nil }
        return Color(rgb: scheme == .dark ? colors.dark : colors.light)
    }

    var body: some View {
        let height = max(measuredHeight, 1)
        let width = height * Self.aspect
        let pixels = min(1024, max(64, Int(width * scale)))
        let still = MediaRequest(url: nameplate.url, maxPixel: pixels, animated: false)
        let moving = isHovered && animates && !reduceMotion && model?.userSettings?.gifAutoPlay != false
            ? nameplate.animatedURL.map { MediaRequest(url: $0, maxPixel: pixels, animated: true) }
            : nil
        let frame = moving.flatMap { MediaPipeline.shared.cached($0) }
            ?? (animationKey == moving?.key ? animation : nil)
        ZStack(alignment: .trailing) {
            if let tint {
                LinearGradient(
                    colors: [tint.opacity(0), tint.opacity(0.3)],
                    startPoint: .leading, endPoint: .trailing)
            }
            Group {
                if let frame, frame.isAnimated {
                    MediaLayer(image: frame, fill: false)
                } else {
                    RemoteImage(request: still, fill: false, placeholder: .clear)
                }
            }
            .frame(width: width, height: height)
        }
        // Without a minimum of 0 the frame would grow to the artwork, which is wider than a short row.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .trailing)
        // Track height only: horizontal sidebar resizing never changes row height and must not
        // re-evaluate every nameplate row on each drag pixel.
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { newHeight in
            if abs(newHeight - measuredHeight) > 0.5, newHeight > 1 { measuredHeight = newHeight }
        }
        .task(id: moving?.key) {
            animation = nil
            animationKey = nil
            if let moving, MediaPipeline.shared.cached(moving) == nil {
                let result = await MediaPipeline.shared.image(moving)
                guard !Task.isCancelled else { return }
                animation = result
                animationKey = moving.key
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Presence dot. Idle / DND / offline glyphs are true cut-outs, so they read correctly on
/// glass and translucent surfaces in both light and dark appearance.
struct StatusDot: View {
    var status: PresenceStatus
    var size: CGFloat
    var ring: Color = .clear

    var body: some View {
        ZStack {
            Circle().fill(status.color)
            Group {
                switch status {
                case .idle: Circle().frame(width: size * 0.5, height: size * 0.5).offset(x: -size * 0.18, y: -size * 0.18)
                case .dnd: Capsule().frame(width: size * 0.55, height: size * 0.18)
                case .offline: Circle().frame(width: size * 0.45, height: size * 0.45)
                case .online, .unknown: EmptyView()
                }
            }
            .blendMode(.destinationOut)
        }
        .compositingGroup()
        .frame(width: size, height: size)
        .padding(size * 0.16)
        .background(Circle().fill(ring))
        .accessibilityLabel(status.label)
    }
}

struct MentionBadge: View {
    var count: Int

    static func announcement(_ count: Int, language: String? = LocalizedString.override) -> String {
        // Only Polish uses a separate paucal label. Other catalogs reuse
        // their ordinary plural or a count-neutral label for this key.
        let few = (2...4).contains(count % 10) && !(12...14).contains(count % 100)
        let key = count == 1 ? "a11y.rail.mention" : (few ? "a11y.rail.mentionsFew" : "a11y.rail.mentions")
        return String(format: LocalizedString.string(key, language: language), count)
    }

    var body: some View {
        Text(count > 99 ? "99+" : "\(count)")
            .contentTransition(.numericText())
            .paneMotion(value: count, duration: 0.15)
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, count < 10 ? 4 : 5.5)
            .frame(minWidth: 16, minHeight: 16)
            .fixedSize()
            .background(Capsule().fill(Color(nsColor: .systemRed)))
            .accessibilityLabel(Self.announcement(count))
    }
}
