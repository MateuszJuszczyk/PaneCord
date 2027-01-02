import SwiftUI

/// A plain bordered button and a menu's symbol are drawn in the tint. The monochrome accent is a
/// graphite made for filled buttons and switches, and as a label in dark mode it makes an enabled
/// button look disabled. While this is set, those labels take the text colour. An accent someone
/// picked is left alone.
private struct PlainLabelsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var plainLabels: Bool {
        get { self[PlainLabelsKey.self] }
        set { self[PlainLabelsKey.self] = newValue }
    }
}

/// Colours the label rather than the tint: the tint also fills a window's default button.
private struct ReadableLabel: ViewModifier {
    @Environment(\.plainLabels) private var plain
    @Environment(\.isEnabled) private var isEnabled
    func body(content: Content) -> some View {
        if plain, isEnabled { content.foregroundStyle(Color.primary) } else { content }
    }
}

private struct ReadableButtonStyle: PrimitiveButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role, action: configuration.trigger) {
            configuration.label.modifier(ReadableLabel())
        }
        .handPointer(isEnabled)
    }
}

/// `.plain` with the hand pointer. macOS shows the hand only where a view asks for it, and a
/// button without a border has nothing else that says it can be clicked.
struct PlainHandButtonStyle: PrimitiveButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        Button(configuration).buttonStyle(.plain).handPointer(isEnabled)
    }
}

extension PrimitiveButtonStyle where Self == PlainHandButtonStyle {
    static var plainHand: PlainHandButtonStyle { PlainHandButtonStyle() }
}

private struct ReadableMenuStyle: MenuStyle {
    @Environment(\.plainLabels) private var plain
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        Group { if plain { Menu(configuration).tint(.primary) } else { Menu(configuration) } }.handPointer(isEnabled)
    }
}

private struct ReadableBordered: ViewModifier {
    @Environment(\.plainLabels) private var plain
    @Environment(\.isEnabled) private var isEnabled
    func body(content: Content) -> some View {
        Group { if plain { content.buttonStyle(.bordered).tint(.primary) } else { content.buttonStyle(.bordered) } }.handPointer(isEnabled)
    }
}

/// A view's main action. It is filled only while it can be used: a filled but disabled button
/// still draws more attention than the enabled ones beside it.
struct MainActionButtonStyle: PrimitiveButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        if isEnabled {
            Button(configuration).buttonStyle(.borderedProminent).handPointer()
        } else {
            // The window fills its default button even while that is disabled.
            Button(configuration).buttonStyle(.bordered).tint(.primary).keyboardShortcut(nil)
        }
    }
}

extension PrimitiveButtonStyle where Self == MainActionButtonStyle {
    static var mainAction: MainActionButtonStyle { MainActionButtonStyle() }
}

extension View {
    /// The accent's tint, with readable labels on plain buttons and menus.
    func accentTint(_ accent: AccentChoice, palette: ThemePalette?, scheme: ColorScheme) -> some View {
        buttonStyle(ReadableButtonStyle())
            .menuStyle(ReadableMenuStyle())
            .environment(\.plainLabels, scheme == .dark && accent == .monochrome && palette?.tint(for: scheme) == nil)
            .tint(accent.tint(palette: palette, scheme: scheme))
    }

    /// `.buttonStyle(.bordered)` with a readable label, for buttons that need the border where
    /// the default style would not draw one.
    func readableBordered() -> some View { modifier(ReadableBordered()) }
}
