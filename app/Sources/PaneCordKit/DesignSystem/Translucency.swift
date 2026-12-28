import AppKit
import SwiftUI

// MARK: - Surface levels

/// How much of the desktop shows through a region of the window. The window itself is a
/// behind-window material; each column adds (or doesn't add) a neutral veil on top of it.
///
/// - `sidebar`: no veil in light mode, a thin near-black one in dark mode. The most
///   translucent part of the window.
/// - `panel`: a light veil (member list inspector).
/// - `content`: the reading surface for chat. A light neutral veil preserves legibility
///   while letting the desktop tint the entire column.
///
/// Reduce Transparency makes every veil fully opaque; Increase Contrast thickens them.
public enum SurfaceLevel {
    case sidebar, panel, content

    func themeColor(in palette: ThemePalette?, scheme: ColorScheme) -> Color? {
        let rgb: UInt32?
        switch self {
        case .sidebar: rgb = palette?.sidebar
        case .panel: rgb = palette?.raised
        case .content: rgb = palette?.chat
        }
        return ThemePalette.surface(rgb, for: scheme)
    }

    /// Dark surfaces are near-black, not the system's mid grey, so text and Liquid Glass stand out.
    func neutralColor(for scheme: ColorScheme) -> Color {
        if scheme == .dark { return Color(white: self == .content ? 0 : 0.03) }
        return Color(nsColor: self == .content ? .textBackgroundColor : .windowBackgroundColor)
    }

    func veilOpacity(reduceTransparency: Bool, contrast: ColorSchemeContrast, scheme: ColorScheme, background: BackgroundStyle = .system,
                     transparency: Double = 0.5, themed: Bool = false) -> Double {
        if reduceTransparency || background == .opaque { return 1 }
        let increased = contrast == .increased
        // Without a theme the dark window is near-black: a black veil over the wallpaper, thinnest
        // in the sidebar. Themes bring their own surface colours and keep their own balance.
        let nearBlack = scheme == .dark && !themed
        let base: Double
        switch self {
        case .sidebar: base = increased ? (nearBlack ? 0.90 : 0.50) : (nearBlack ? 0.24 : 0)
        case .panel: base = increased ? 0.96 : (nearBlack ? 0.30 : (scheme == .dark ? 0.88 : 0.90))
        case .content: base = increased ? 0.99 : (nearBlack ? 0.68 : (scheme == .dark ? 0.94 : 0.95))
        }
        // Increase Contrast keeps its thick veils whatever the user's preference.
        guard !increased else { return base }
        // 0…0.5 thickens the standard veil toward opaque; 0.5…1 thins it to 40 %.
        let t = min(1, max(0, transparency))
        return t <= 0.5 ? 1 - (1 - base) * (t / 0.5) : base * (1 - 1.2 * (t - 0.5))
    }
}

/// A reading surface over the window material, with native system colors by default.
struct SurfaceVeil: View {
    var level: SurfaceLevel
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @Environment(\.backgroundStylePreference) private var backgroundStyle
    @Environment(\.windowTransparencyPreference) private var transparency
    @Environment(\.communityThemePalette) private var palette

    var body: some View {
        let themeColor = level.themeColor(in: palette, scheme: scheme)
        let opacity = level.veilOpacity(reduceTransparency: reduceTransparency, contrast: contrast, scheme: scheme, background: backgroundStyle,
                                         transparency: transparency, themed: themeColor != nil)
        // Give the palette a visible tint even in the sidebar while keeping the glass
        // and the difference in translucency between the columns.
        let fill = themeColor?.opacity(0.66 + 0.34 * opacity)
            ?? level.neutralColor(for: scheme).opacity(opacity)
        Rectangle()
            .fill(fill)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct BackgroundStylePreferenceKey: EnvironmentKey {
    static let defaultValue: BackgroundStyle = .system
}

private struct WindowTransparencyPreferenceKey: EnvironmentKey {
    static let defaultValue: Double = 0.5
}

extension EnvironmentValues {
    var backgroundStylePreference: BackgroundStyle {
        get { self[BackgroundStylePreferenceKey.self] }
        set { self[BackgroundStylePreferenceKey.self] = newValue }
    }
    var windowTransparencyPreference: Double {
        get { self[WindowTransparencyPreferenceKey.self] }
        set { self[WindowTransparencyPreferenceKey.self] = newValue }
    }
}

extension View {
    /// Places a translucent neutral surface behind this view, extending under the toolbar.
    func surface(_ level: SurfaceLevel) -> some View {
        background { SurfaceVeil(level: level).ignoresSafeArea() }
    }
}

// MARK: - Behind-window material

/// One place that chooses the native material for each vibrancy context, so windows and panes
/// stay consistent instead of scattering raw materials through the views.
///
/// The whole window shares one behind-window effect view. Reading veils (`SurfaceLevel`) sit on
/// top of it, and floating controls use Liquid Glass (`.glassEffect`) rather than a second
/// material, so the app never blurs the same region twice.
enum VibrancyMaterial {
    /// The whole window's behind-window material.
    case window
    /// A narrow pane drawn over the window material (member list, secondary window chrome).
    case panel
    /// Floating chrome that needs a material fallback when Liquid Glass is not used.
    case overlay

    func material(for scheme: ColorScheme) -> NSVisualEffectView.Material {
        switch self {
        case .window:
            // Light mode: light `.sidebar` and `.popover` are practically opaque. Dark mode
            // starts from `.fullScreenUI` (the most wallpaper colour through) and darkens it
            // with a near-black veil.
            scheme == .dark ? .fullScreenUI : .hudWindow
        case .panel:
            .sidebar
        case .overlay:
            .hudWindow
        }
    }
}

/// Real behind-window translucency: an `NSVisualEffectView` blending with the desktop and
/// windows behind PaneCord. The system makes it opaque when Reduce Transparency is on.
struct BehindWindowMaterial: NSViewRepresentable {
    var material: NSVisualEffectView.Material = VibrancyMaterial.panel.material(for: .light)

    /// The window material for an appearance.
    static func window(for scheme: ColorScheme) -> NSVisualEffectView.Material {
        VibrancyMaterial.window.material(for: scheme)
    }

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = TransparentWindowEffectView()
        view.blendingMode = .behindWindow
        // Keep the wallpaper visible while another app is in front.
        view.state = .active
        view.material = material
        view.isEmphasized = false
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        if view.material != material { view.material = material }
    }
}

// MARK: - Shared window chrome

/// Shared vibrancy for any top-level window: one behind-window material plus a neutral reading
/// veil. Every window uses this, so secondary windows match the main window and respect Reduce
/// Transparency, Increase Contrast, the Glass/Opaque preference and theme palettes.
struct TranslucentBackdrop: View {
    var level: SurfaceLevel
    var style: BackgroundStyle = .system

    var body: some View {
        ZStack {
            // Material at the back, reading veil on top.
            WindowBackground(style: style)
            SurfaceVeil(level: level)
        }
        .ignoresSafeArea()
    }
}

public extension View {
    /// Places the shared behind-window vibrancy and reading veil behind a top-level window.
    func translucentWindow(level: SurfaceLevel = .content, style: BackgroundStyle = .system) -> some View {
        background { TranslucentBackdrop(level: level, style: style) }
    }
}

// MARK: - Composer glass

/// The message field's glass. In dark mode it is clear, so messages scrolling underneath bend
/// at its edges, with enough black for the typed text to stay readable and a lit rim. How
/// clear it gets still follows the Liquid Glass setting in System Settings.
private struct ComposerGlass<S: InsettableShape>: ViewModifier {
    var shape: S
    var tint: Color?
    var rim: Double
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let clear = scheme == .dark && contrast == .standard && !reduceTransparency
        // The rim is part of the glass content: an overlay outside it is drawn under the glass.
        content
            .background {
                if clear {
                    shape.strokeBorder(Self.light, lineWidth: 1)
                        .opacity(rim)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .glassEffect((clear ? Glass.clear.tint(tint ?? .black.opacity(0.5)) : .regular.tint(tint)).interactive(), in: shape)
    }

    private static var light: LinearGradient {
        LinearGradient(stops: [.init(color: .white.opacity(0.26), location: 0),
                               .init(color: .white.opacity(0.05), location: 0.35),
                               .init(color: .white.opacity(0.04), location: 0.65),
                               .init(color: .white.opacity(0.16), location: 1)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

extension View {
    func composerGlass(in shape: some InsettableShape, tint: Color? = nil, rim: Double = 1) -> some View {
        modifier(ComposerGlass(shape: shape, tint: tint, rim: rim))
    }
}

// MARK: - Status banner

/// Inline error with a retry action, floating as Liquid Glass under the toolbar.
struct GlassStatusBanner: View {
    var message: String
    var retryTitle = LocalizedString.string("common.retry")
    var isRetryDisabled = false
    var selectable = false
    var retry: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            messageText
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(retryTitle, action: retry)
                .disabled(isRetryDisabled)
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .transition(.paneBanner)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var messageText: some View {
        if selectable { Text(message).textSelection(.enabled) } else { Text(message) }
    }
}

/// SwiftUI may attach the representable after window creation. Configure the actual owning
/// window here instead of relying on the appearance of a transparent SwiftUI background.
private final class TransparentWindowEffectView: NSVisualEffectView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        window.isOpaque = false
        window.backgroundColor = .clear
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
    }
}
