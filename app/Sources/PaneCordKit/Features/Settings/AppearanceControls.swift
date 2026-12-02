import SwiftUI

struct AppearanceModePicker: View {
    @Binding var selection: AppearanceMode

    private var title: String { LocalizedString.string("settings.account.themeField") }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).accessibilityHidden(true)
            HStack(alignment: .top, spacing: 8) {
                ForEach(AppearanceMode.allCases) { mode in
                    AppearanceModeButton(mode: mode, isSelected: mode == selection) { selection = mode }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

private struct AppearanceModeButton: View {
    let mode: AppearanceMode
    let isSelected: Bool
    let action: () -> Void

    private var title: String {
        switch mode {
        case .system: mode.title
        case .light: LocalizedString.string("settings.account.themeLight")
        case .dark: LocalizedString.string("settings.account.themeDark")
        }
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 1) {
                    if mode != .dark { AppearanceWindowSample(isDark: false) }
                    if mode != .light { AppearanceWindowSample(isDark: true) }
                }
                .frame(height: 54)
                .clipShape(.rect(cornerRadius: 6))
                .hairline(cornerRadius: 6)
                .accessibilityHidden(true)

                HStack {
                    Text(title)
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        .accessibilityHidden(true)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(isSelected ? 0.07 : 0.035), in: .rect(cornerRadius: 9))
            .hairline(cornerRadius: 9)
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 9).strokeBorder(.tint, lineWidth: 1.5)
                }
            }
            .contentShape(.rect(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct AppearanceWindowSample: View {
    let isDark: Bool

    private var ink: Color { isDark ? .white : .black }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(0..<3) { _ in Circle().fill(ink.opacity(0.28)).frame(width: 4, height: 4) }
            }
            .padding(.leading, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 13)
            .background(ink.opacity(0.05))

            HStack(spacing: 0) {
                VStack(spacing: 4) {
                    Capsule().fill(ink.opacity(0.24)).frame(height: 3)
                    Capsule().fill(ink.opacity(0.13)).frame(height: 3)
                }
                .padding(5)
                .frame(width: 22)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(ink.opacity(0.085))

                VStack(alignment: .leading, spacing: 4) {
                    Capsule().fill(ink.opacity(0.28)).frame(maxWidth: 36).frame(height: 3)
                    Capsule().fill(ink.opacity(0.14)).frame(maxWidth: 58).frame(height: 3)
                }
                .padding(6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .background(Color(white: isDark ? 0.14 : 0.98))
    }
}

struct AppearanceAccentPicker: View {
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Binding var selection: AccentChoice
    let mode: AppearanceMode
    let communityTheme: CommunityTheme?

    private var title: String { LocalizedString.string("settings.appearance.accent") }

    private var scheme: ColorScheme {
        switch mode {
        case .system: systemScheme
        case .light: .light
        case .dark: .dark
        }
    }

    var body: some View {
        let palette = communityTheme?.palette(for: scheme, contrast: contrast)
        VStack(alignment: .leading, spacing: 8) {
            Text(title).accessibilityHidden(true)
            HStack(alignment: .top, spacing: 8) {
                ForEach(AccentChoice.allCases) { choice in
                    let label = choice == .system && communityTheme != nil
                        ? LocalizedString.string("settings.themes.automaticAccent") : choice.title
                    AccentSwatchButton(title: label, color: choice.tint(palette: palette, scheme: scheme), isAutomatic: choice == .system,
                                       isSelected: choice == selection) { selection = choice }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

private struct AccentSwatchButton: View {
    let title: String
    let color: Color
    let isAutomatic: Bool
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Circle()
                    .fill(color)
                    .overlay { Circle().strokeBorder(.primary.opacity(0.17), lineWidth: 1) }
                    .overlay {
                        if isAutomatic {
                            Image(systemName: "laptopcomputer")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(3)
                                .background(.black.opacity(0.68), in: .circle)
                        } else if isSelected {
                            checkmark
                        }
                    }
                    .padding(3)
                    .overlay { Circle().strokeBorder(.primary.opacity(isSelected ? 0.72 : 0), lineWidth: 1.5) }
                    .frame(width: 34, height: 34)
                    .overlay(alignment: .bottomTrailing) {
                        if isAutomatic && isSelected { checkmark }
                    }
                    .accessibilityHidden(true)

                Text(title)
                    .font(.caption)
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 3)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var checkmark: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(.white)
            .padding(3)
            .background(.black.opacity(0.68), in: .circle)
    }
}
