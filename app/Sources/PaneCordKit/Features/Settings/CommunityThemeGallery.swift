import SwiftUI

struct CommunityThemeGallery: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(AppModel.self) private var model

    @State private var catalog: LoadState<[CommunityThemeCatalog.Entry]> = .loading
    @State private var preview: LoadState<CommunityTheme> = .loading
    @State private var selectedID: String?
    @State private var previewMode: AppearanceMode = .light
    @State private var catalogAttempt = 0
    @State private var previewAttempt = 0

    private enum LoadState<Value> {
        case loading, loaded(Value), failed
    }

    private var selectedEntry: CommunityThemeCatalog.Entry? {
        guard case .loaded(let entries) = catalog else { return nil }
        return entries.first { $0.id == selectedID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(LocalizedString.string("settings.themes.title"))
                .font(.title2.bold())
            Text(LocalizedString.string("settings.themes.scope"))
                .foregroundStyle(.secondary)
            switch catalog {
            case .loading:
                ProgressView(LocalizedString.string("settings.themes.loading"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loaded(let entries) where !entries.isEmpty:
                HStack(spacing: 0) {
                    List(entries, selection: $selectedID) { entry in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.manifest.name)
                            Text(entry.manifest.author).font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(entry.id)
                    }
                    .frame(width: 185)
                    Divider()
                    previewPane.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .clipShape(.rect(cornerRadius: 8))
                .hairline(cornerRadius: 8)
            case .loaded:
                Text(LocalizedString.string("settings.themes.empty"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed:
                failure("settings.themes.catalogError") { catalogAttempt += 1 }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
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
        .task(id: catalogAttempt, loadCatalog)
        .task(id: PreviewRequest(id: selectedID, attempt: previewAttempt), loadPreview)
    }

    private struct PreviewRequest: Equatable {
        let id: String?
        let attempt: Int
    }

    private var selectedTheme: CommunityTheme? {
        guard case .loaded(let theme) = preview, theme.id == selectedID else { return nil }
        return theme
    }

    @ViewBuilder private var previewPane: some View {
        if let entry = selectedEntry {
            VStack(alignment: .leading, spacing: 10) {
                Text(entry.manifest.name).font(.headline)
                Text(entry.manifest.license).font(.caption).foregroundStyle(.secondary)
                switch preview {
                case .failed:
                    failure("settings.themes.previewError") { previewAttempt += 1 }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .loaded(let theme) where theme.id == entry.id:
                    Picker(LocalizedString.string("settings.themes.previewMode"), selection: $previewMode) {
                        Text(LocalizedString.string("settings.account.themeLight")).tag(AppearanceMode.light)
                        Text(LocalizedString.string("settings.account.themeDark")).tag(AppearanceMode.dark)
                    }
                    .pickerStyle(.segmented)
                    let previewScheme: ColorScheme = previewMode == .dark ? .dark : .light
                    let palette = theme.palette(for: previewScheme, contrast: contrast)
                    ThemePalettePreview(palette: palette, appearance: model.appearance, scheme: previewScheme)
                    if palette == nil {
                        Text(LocalizedString.string(contrast == .increased
                            ? "settings.themes.increasedContrast" : "settings.themes.missingVariant"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                default:
                    ProgressView(LocalizedString.string("settings.themes.previewLoading"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .padding(12)
        } else {
            Text(LocalizedString.string("settings.themes.choose"))
                .foregroundStyle(.secondary)
                .padding()
        }
    }

    private func failure(_ key: String, retry: @escaping () -> Void) -> some View {
        VStack(spacing: 8) {
            Text(LocalizedString.string(key)).multilineTextAlignment(.center)
            Button(LocalizedString.string("common.retry"), action: retry)
        }
    }

    private func loadCatalog() async {
        catalog = .loading
        do {
            let entries = try await CommunityThemeCatalog.browse()
            try Task.checkCancellation()
            catalog = .loaded(entries)
        } catch {
            if !Task.isCancelled { catalog = .failed }
        }
    }

    private func loadPreview() async {
        preview = .loading
        guard let entry = selectedEntry else { return }
        do {
            let theme = try await CommunityThemeCatalog.preview(entry)
            try Task.checkCancellation()
            preview = .loaded(theme)
        } catch {
            if !Task.isCancelled { preview = .failed }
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
