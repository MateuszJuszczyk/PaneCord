import SwiftUI

struct CommunityThemeGallery: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(AppModel.self) private var model

    @State private var selectedID: String?
    @State private var previewMode: AppearanceMode = .light

    private var themes: [CommunityTheme] { CommunityThemeCatalog.bundledThemes }

    private var selectedTheme: CommunityTheme? {
        themes.first { $0.id == selectedID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(LocalizedString.string("settings.themes.title"))
                .font(.title2.bold())
            Text(LocalizedString.string("settings.themes.scope"))
                .foregroundStyle(.secondary)
            HStack(spacing: 0) {
                List(selection: $selectedID) {
                    ForEach(themes, id: \.id) { theme in
                        Text(theme.name)
                            .tag(theme.id)
                    }
                }
                .frame(width: 185)
                Divider()
                previewPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .paneMotion(value: selectedID)
            }
            .clipShape(.rect(cornerRadius: 8))
            .hairline(cornerRadius: 8)
            HStack {
                Spacer()
                Button(LocalizedString.string("common.cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(LocalizedString.string("settings.themes.apply")) {
                    guard let theme = selectedTheme else { return }
                    model.appearance.communityTheme = theme
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedTheme == nil)
            }
        }
        .padding(20)
        .frame(width: 555, height: 440)
        .onAppear { previewMode = scheme == .dark ? .dark : .light }
    }

    @ViewBuilder private var previewPane: some View {
        if let theme = selectedTheme {
            VStack(alignment: .leading, spacing: 10) {
                Text(theme.name).font(.headline)
                Picker(LocalizedString.string("settings.themes.previewMode"), selection: $previewMode) {
                    Text(LocalizedString.string("settings.account.themeLight")).tag(AppearanceMode.light)
                    Text(LocalizedString.string("settings.account.themeDark")).tag(AppearanceMode.dark)
                }
                .pickerStyle(.segmented)
                let previewScheme: ColorScheme = previewMode == .dark ? .dark : .light
                let palette = theme.palette(for: previewScheme, contrast: contrast)
                ThemePalettePreview(palette: palette, appearance: model.appearance, scheme: previewScheme)
                    .paneMotion(value: previewMode)
                if palette == nil {
                    Text(LocalizedString.string(contrast == .increased
                        ? "settings.themes.increasedContrast" : "settings.themes.missingVariant"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
        } else {
            Text(LocalizedString.string("settings.themes.choose"))
                .foregroundStyle(.secondary)
                .padding()
        }
    }
}

private struct ThemePalettePreview: View {
    let palette: ThemePalette?
    let appearance: AppearanceSettings
    let scheme: ColorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        HStack(spacing: 1) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: "number").foregroundStyle(tint)
                line(24)
                line(34)
            }
            .frame(width: 49)
            .frame(maxHeight: .infinity)
            .background { SurfaceVeil(level: .sidebar) }

            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: "bubble.left.fill").foregroundStyle(tint)
                Text(LocalizedString.string("settings.themes.sampleMessage"))
                    .font(.caption)
                line(70)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background { SurfaceVeil(level: .content) }

            VStack(spacing: 8) {
                Image(systemName: "person.2").foregroundStyle(.secondary)
                line(28)
                line(20)
            }
            .frame(width: 46)
            .frame(maxHeight: .infinity)
            .background { SurfaceVeil(level: .panel) }
        }
        .frame(height: 100)
        .background {
            ZStack {
                Color(nsColor: .windowBackgroundColor)
                if let base = palette?.windowColor(for: scheme, background: appearance.background, reduceTransparency: reduceTransparency) {
                    base
                }
            }
        }
        .clipShape(.rect(cornerRadius: 8))
        .hairline(cornerRadius: 8)
        .environment(\.communityThemePalette, palette)
        .environment(\.backgroundStylePreference, appearance.background)
        .environment(\.windowTransparencyPreference, appearance.transparency)
        .environment(\.colorScheme, scheme)
        .accessibilityHidden(true)
    }

    private var tint: Color { appearance.accent.tint(palette: palette, scheme: scheme) }

    private func line(_ width: CGFloat) -> some View {
        Capsule().fill(.primary.opacity(0.20)).frame(width: width, height: 3)
    }
}
