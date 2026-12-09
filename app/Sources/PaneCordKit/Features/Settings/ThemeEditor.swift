import SwiftUI
import UniformTypeIdentifiers

/// A custom theme being edited. Unset colours keep the built-in appearance.
struct ThemeDraft: Equatable {
    static let defaultBodySize = 15.0
    static let defaultRadius = 8.0

    var name: String
    var light = ThemePalette(colors: [:])
    var dark = ThemePalette(colors: [:])
    var bodySize = ThemeDraft.defaultBodySize
    var radius = ThemeDraft.defaultRadius

    init(theme: CommunityTheme?, fallbackName: String) {
        name = theme?.name ?? fallbackName
        guard let theme else { return }
        light = theme.light ?? light
        dark = theme.dark ?? dark
        bodySize = theme.bodySize ?? bodySize
        radius = theme.radius ?? radius
    }

    var theme: CommunityTheme {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? LocalizedString.string("themeEditor.defaultName") : trimmed
        return CommunityTheme(id: CustomThemeStore.idPrefix + ThemePackage.slug(name), name: name,
                              light: light.isEmpty ? nil : light, dark: dark.isEmpty ? nil : dark,
                              bodySize: bodySize == Self.defaultBodySize ? nil : bodySize,
                              radius: radius == Self.defaultRadius ? nil : radius)
    }
}

/// Keeps the last custom theme, so applying a catalog theme does not lose it.
enum CustomThemeStore {
    static let idPrefix = "custom-"
    private static let key = "PaneCord.customTheme"

    static func load(from defaults: UserDefaults = .standard) -> CommunityTheme? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(CommunityTheme.self, from: $0) }
    }

    static func save(_ theme: CommunityTheme, to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(theme) { defaults.set(data, forKey: key) }
    }
}

struct ThemePackageDocument: FileDocument {
    static var type: UTType { UTType(filenameExtension: ThemePackage.fileExtension) ?? .json }
    static var readableContentTypes: [UTType] { [type, .json] }
    var data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// The Appearance rows that create, edit, import and export a custom theme.
struct CustomThemeSection: View {
    @Environment(AppModel.self) private var model
    @State private var editing: Editing?
    @State private var isImporting = false
    @State private var exported: ThemePackageDocument?
    @State private var isExporting = false
    @State private var error: String?

    private struct Editing: Identifiable {
        let id = UUID()
        var draft: ThemeDraft
    }

    var body: some View {
        Section(LocalizedString.string("themeEditor.section")) {
            HStack {
                Button(LocalizedString.string("themeEditor.edit")) {
                    let current = model.appearance.communityTheme
                    let own = current?.id.hasPrefix(CustomThemeStore.idPrefix) == true ? current : nil
                    editing = Editing(draft: ThemeDraft(theme: own ?? current ?? CustomThemeStore.load(),
                                                        fallbackName: LocalizedString.string("themeEditor.defaultName")))
                }
                Button(LocalizedString.string("themeEditor.import")) { isImporting = true }
                Button(LocalizedString.string("themeEditor.export")) { export() }
                    .disabled(model.appearance.communityTheme == nil)
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .sheet(item: $editing) { ThemeEditorSheet(draft: $0.draft) }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: ThemePackageDocument.readableContentTypes) { result in
            guard case .success(let url) = result else { return }
            importTheme(url)
        }
        .fileExporter(isPresented: $isExporting, document: exported, contentType: ThemePackageDocument.type,
                      defaultFilename: model.appearance.communityTheme.map { ThemePackage.slug($0.name) }) { result in
            if case .failure(let failure) = result { error = failure.localizedDescription }
        }
    }

    private func importTheme(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= ThemePackage.sizeLimit else { throw ThemePackage.Failure.tooLarge }
            model.appearance.communityTheme = try ThemePackage.decode(Data(contentsOf: url))
            error = nil
        } catch {
            self.error = (error as? ThemePackage.Failure)?.message ?? ThemePackage.Failure.notATheme.message
        }
    }

    private func export() {
        guard let theme = model.appearance.communityTheme, let data = try? ThemePackage.encode(theme) else { return }
        exported = ThemePackageDocument(data: data)
        isExporting = true
    }
}

struct ThemeEditorSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State var draft: ThemeDraft
    @State private var editsDark: Bool?

    private var dark: Bool { editsDark ?? (scheme == .dark) }
    private var palette: Binding<ThemePalette> { dark ? $draft.dark : $draft.light }

    private static let tokens: [(key: String, path: WritableKeyPath<ThemePalette, UInt32?>)] = [
        ("accent", \.accent), ("base", \.base), ("sidebar", \.sidebar), ("chat", \.chat),
        ("raised", \.raised), ("text", \.text), ("muted", \.muted),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(LocalizedString.string("themeEditor.title")).font(.headline)
            HStack(alignment: .top, spacing: 14) {
                Form {
                    TextField(LocalizedString.string("themeEditor.name"), text: $draft.name)
                    Picker(LocalizedString.string("themeEditor.variant"), selection: Binding(
                        get: { dark }, set: { editsDark = $0 })) {
                        Text(LocalizedString.string("themeEditor.light")).tag(false)
                        Text(LocalizedString.string("themeEditor.dark")).tag(true)
                    }
                    .pickerStyle(.segmented)
                    Section(LocalizedString.string("themeEditor.colors")) {
                        ForEach(Self.tokens, id: \.key) { token in colorRow(token.key, token.path) }
                    }
                    Section(LocalizedString.string("themeEditor.shape")) {
                        slider("themeEditor.radius", $draft.radius, 0...24)
                        slider("themeEditor.textSize", $draft.bodySize, 10...22)
                    }
                }
                .formStyle(.grouped)
                .frame(width: 330)
                ThemePreview(draft: draft, dark: dark)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: dark)
            }
            HStack {
                Spacer()
                Button(LocalizedString.string("common.cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(LocalizedString.string("themeEditor.apply")) {
                    let theme = draft.theme
                    CustomThemeStore.save(theme)
                    model.appearance.communityTheme = theme
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 640, height: 520)
    }

    private func slider(_ key: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        LabeledContent(LocalizedString.string(key)) {
            HStack {
                Slider(value: value, in: range, step: 1) { Text(LocalizedString.string(key)) }
                    .labelsHidden()
                Text(Int(value.wrappedValue), format: .number).monospacedDigit().frame(width: 24, alignment: .trailing)
            }
        }
    }

    private func colorRow(_ key: String, _ path: WritableKeyPath<ThemePalette, UInt32?>) -> some View {
        let value = palette.wrappedValue[keyPath: path]
        let title = LocalizedString.string("themeEditor.color.\(key)")
        return VStack(alignment: .leading, spacing: 2) {
            LabeledContent(title) {
                HStack(spacing: 8) {
                    Button {
                        palette.wrappedValue[keyPath: path] = nil
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .buttonStyle(.borderless)
                    .opacity(value == nil ? 0 : 1)
                    .disabled(value == nil)
                    .help(LocalizedString.string("themeEditor.useDefault", title))
                    .accessibilityLabel(LocalizedString.string("themeEditor.useDefault", title))
                    ColorPicker(title, selection: Binding(
                        get: { value.map { Color(rgb: $0) } ?? .clear },
                        set: { palette.wrappedValue[keyPath: path] = Self.rgb($0) }), supportsOpacity: false)
                        .labelsHidden()
                }
            }
            if let value, !Self.applies(value, token: key, dark: dark) {
                Text(LocalizedString.string(dark ? "themeEditor.ignoredDark" : "themeEditor.ignoredLight"))
                    .font(.caption2).foregroundStyle(.orange)
            }
        }
    }

    /// Whether the app will use this colour, by the same legibility rules it renders with.
    static func applies(_ rgb: UInt32, token: String, dark: Bool) -> Bool {
        let scheme: ColorScheme = dark ? .dark : .light
        switch token {
        case "accent":
            var palette = ThemePalette(colors: [:])
            palette.accent = rgb
            return palette.tint(for: scheme) != nil
        case "text": return ThemePalette.readable(rgb, muted: false, for: scheme) != nil
        case "muted": return ThemePalette.readable(rgb, muted: true, for: scheme) != nil
        default: return ThemePalette.surface(rgb, for: scheme) != nil
        }
    }

    private static func rgb(_ color: Color) -> UInt32? {
        guard let value = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        let channel: (CGFloat) -> UInt32 = { UInt32((min(1, max(0, $0)) * 255).rounded()) }
        return channel(value.redComponent) << 16 | channel(value.greenComponent) << 8 | channel(value.blueComponent)
    }
}

/// A miniature of the window drawn with the draft.
private struct ThemePreview: View {
    var draft: ThemeDraft
    var dark: Bool

    var body: some View {
        let palette = dark ? draft.dark : draft.light
        let scheme: ColorScheme = dark ? .dark : .light
        let surface: (UInt32?, Double) -> Color = { rgb, fallback in
            ThemePalette.surface(rgb, for: scheme) ?? Color(white: fallback)
        }
        let primary = ThemePalette.readable(palette.text, muted: false, for: scheme) ?? Color.primary
        let muted = ThemePalette.readable(palette.muted, muted: true, for: scheme) ?? Color.secondary
        let accent = palette.tint(for: scheme) ?? AccentChoice.monochrome.tint(palette: nil, scheme: scheme)
        var type = Typography.shared.style
        type.scale = draft.bodySize / ThemeDraft.defaultBodySize
        type.radius = draft.radius
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(["general", "random"], id: \.self) { name in
                    Label(name, systemImage: "number").font(type.text(size: 12))
                }
                Spacer()
            }
            .padding(10)
            .frame(width: 92, alignment: .leading)
            .background(surface(palette.sidebar ?? palette.base, dark ? 0.13 : 0.93))
            VStack(alignment: .leading, spacing: 8) {
                Text("Wumpus").font(type.text(size: 14, weight: .semibold))
                Text(LocalizedString.string("themeEditor.previewMessage")).font(type.text(size: 14.5))
                    .fixedSize(horizontal: false, vertical: true)
                Text(LocalizedString.string("themeEditor.previewMuted")).font(type.text(size: 11.5))
                    .foregroundStyle(muted)
                Text("let theme = true").font(type.code(size: 12))
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(surface(palette.raised, dark ? 0.18 : 0.96),
                                in: RoundedRectangle(cornerRadius: type.cornerRadius(10), style: .continuous))
                Spacer()
                HStack {
                    Text(LocalizedString.string("themeEditor.previewComposer")).font(type.text(size: 13))
                        .foregroundStyle(muted)
                    Spacer()
                    Image(systemName: "arrow.up.circle.fill").foregroundStyle(accent)
                }
                .padding(8)
                .background(surface(palette.raised, dark ? 0.18 : 0.96),
                            in: RoundedRectangle(cornerRadius: type.cornerRadius(14), style: .continuous))
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(surface(palette.chat ?? palette.base, dark ? 0.10 : 1))
        }
        .foregroundStyle(primary)
        .environment(\.colorScheme, scheme)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(.rect(cornerRadius: 8))
        .hairline(cornerRadius: 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(LocalizedString.string("themeEditor.preview"))
    }
}
