import SwiftUI

// MARK: - Tokens

/// Shared geometry for navigation and reading surfaces (points).
enum LayoutMetrics {
    static let railWidth: CGFloat = 68
    static let railIcon: CGFloat = 44
    static let sidebarAvatar: CGFloat = 32
    static let sidebarRow: CGFloat = 44
    static let rowRadius: CGFloat = 8
    static let columnInset: CGFloat = 16
    static let control: CGFloat = 32
    /// The sidebar user panel and the chat composer form one line across the window:
    /// same single-line height, same distance from the window's bottom edge.
    static let bottomBarHeight: CGFloat = 48
    static let bottomBarInset: CGFloat = 8
    /// Constant space kept above the composer for the typing indicator, so it can fade in
    /// and out without moving the message list.
    static let typingIndicatorHeight: CGFloat = 24
}


public extension AccentChoice {
    /// System colors adapt to the current appearance and accessibility settings.
    var color: Color {
        switch self {
        case .system: .accentColor
        case .blue: Color(nsColor: .systemBlue)
        case .purple: Color(nsColor: .systemPurple)
        case .green: Color(nsColor: .systemGreen)
        }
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
}

extension PresenceStatus {
    var color: Color {
        switch self {
        case .online: Color(red: 0.14, green: 0.65, blue: 0.35)
        case .idle: Color(red: 0.94, green: 0.70, blue: 0.20)
        case .dnd: Color(red: 0.95, green: 0.25, blue: 0.26)
        case .offline, .unknown: Color.gray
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
    public init(style: BackgroundStyle) { self.style = style }
    public var body: some View {
        switch style {
        case .system: BehindWindowMaterial(material: BehindWindowMaterial.window(for: scheme)).ignoresSafeArea()
        case .opaque: Color(nsColor: .windowBackgroundColor).ignoresSafeArea()
        }
    }
}

/// Fully opaque reading surface (system text background). Chat uses the translucent
/// `SurfaceLevel.content` veil instead; this stays for places that must not show through.
extension Color {
    static var contentSurface: Color { Color(nsColor: .textBackgroundColor) }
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

    private var showsDot: Bool { showsStatus && user.status != .unknown }
    private var dotSize: CGFloat { max(9, size * 0.3) }
    private var dotOffset: CGFloat { size * 0.04 }

    /// Discord paints a decoration this much larger than the avatar it surrounds.
    static let decorationScale: CGFloat = 1.2

    /// The decoration to draw, or nil when the user has none or the rental ran out.
    private var decoration: AvatarDecoration? {
        guard let decoration = user.avatarDecoration, decoration.isActive() else { return nil }
        return decoration
    }

    var body: some View {
        avatar
            .overlay {
                if let decoration {
                    // The preset is a transparent PNG sized to the ring, so it needs no mask.
                    MediaImage(url: decoration.url, size: size * Self.decorationScale, initials: "")
                        .frame(width: size * Self.decorationScale, height: size * Self.decorationScale)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: size, height: size)
    }

    private var avatar: some View {
        MediaImage(url: user.avatarURL, size: size, initials: user.initials)
            .clipShape(Circle())
            .frame(width: size, height: size)
            .mask {
                ZStack(alignment: .bottomTrailing) {
                    Rectangle()
                    if showsDot {
                        Circle()
                            .frame(width: dotSize * 1.32, height: dotSize * 1.32)
                            .offset(x: dotOffset, y: dotOffset)
                            .blendMode(.destinationOut)
                    }
                }
                .compositingGroup()
            }
            .overlay(alignment: .bottomTrailing) {
                if showsDot {
                    StatusDot(status: user.status, size: dotSize, ring: statusRing)
                        .offset(x: dotOffset, y: dotOffset)
                }
            }
            .accessibilityLabel(user.displayName)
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
}

/// A display name painted with the user's Nitro style, falling back to the role colour. The
/// gradient is a foreground style, so it never changes the text's layout.
struct StyledName: View {
    var text: String
    var style: NameStyle?
    var fallback: Color = .primary

    var body: some View {
        if let style, let colors = style.gradientColors {
            Text(text).foregroundStyle(
                LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
        } else {
            Text(text).foregroundStyle(style?.solidColor ?? fallback)
        }
    }
}

/// A profile effect drawn behind a card: every layer scaled from the authored 450 x 880 canvas
/// onto the card, painted back to front. The layers are animated artwork, but only their first
/// frame is drawn, so the effect is a still backdrop rather than a playing animation.
struct ProfileEffectBackdrop: View {
    var effect: ProfileEffect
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
                    RemoteImage(
                        request: MediaRequest(
                            url: layer.url,
                            maxPixel: min(1024, max(64, Int(max(width, height) * mediaScale))),
                            animated: false),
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
    @Environment(\.colorScheme) private var scheme

    /// Discord paints the artwork right-aligned at row height with this width-to-height ratio.
    static let aspect: CGFloat = 16.0 / 3.0

    /// The palette tint for the current appearance, or nil when the palette draws none.
    private var tint: Color? {
        guard let colors = nameplate.palette.colors else { return nil }
        return Color(rgb: scheme == .dark ? colors.dark : colors.light)
    }

    var body: some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                RemoteImage(
                    request: MediaRequest(
                        url: nameplate.url,
                        maxPixel: min(1024, max(64, Int(height * Self.aspect * mediaScale))),
                        animated: false),
                    fill: true, placeholder: .clear)
                    .frame(width: height * Self.aspect, height: height)
            }
            .background {
                if let tint {
                    LinearGradient(
                        colors: [tint.opacity(0), tint.opacity(0.3)],
                        startPoint: .leading, endPoint: .trailing)
                }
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
    var body: some View {
        Text(count > 99 ? "99+" : "\(count)")
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .frame(minWidth: 18, minHeight: 18)
            .background(Capsule().fill(Color(red: 0.93, green: 0.26, blue: 0.27)))
            .accessibilityLabel("\(count) mentions")
    }
}
