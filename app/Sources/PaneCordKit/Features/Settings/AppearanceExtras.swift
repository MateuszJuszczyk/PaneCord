import SwiftUI
import UniformTypeIdentifiers

/// Choose, import and reset the fonts used for message text and code.
struct FontSettingsSection: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var library: FontLibrary = .shared
    @State private var importing: FontLibrary.Role?
    @State private var error: String?
    @State private var families: [String] = []

    var body: some View {
        Section(LocalizedString.string("fonts.section")) {
            ForEach(FontLibrary.Role.allCases) { role in row(role) }
            Text(LocalizedString.string("fonts.note")).font(.caption).foregroundStyle(.secondary)
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .task(id: library.faces) { families = library.installedFamilies() }
        .fileImporter(isPresented: Binding(get: { importing != nil }, set: { if !$0 { importing = nil } }),
                      allowedContentTypes: [UTType(filenameExtension: "ttf"), UTType(filenameExtension: "otf")]
                        .compactMap(\.self)) { result in
            guard let role = importing, case .success(let url) = result else { return }
            do {
                try library.importFont(from: url, for: role)
                error = nil
            } catch {
                self.error = (error as? FontLibrary.Failure)?.message ?? FontLibrary.Failure.unreadable.message
            }
        }
    }

    private func row(_ role: FontLibrary.Role) -> some View {
        let face = library.faces[role]
        let title = LocalizedString.string("fonts.role.\(role.rawValue)")
        return LabeledContent(title) {
            HStack(spacing: 8) {
                Picker(LocalizedString.string("fonts.chooseFor", title), selection: selection(role)) {
                    Text(LocalizedString.string("fonts.system")).tag(FontChoice.system)
                    if let face, face.file != nil { Text(face.displayName).tag(FontChoice.imported) }
                    Divider()
                    // The current font stays listed while the families load.
                    if let face, face.file == nil, !families.contains(face.displayName) {
                        Text(face.displayName).tag(FontChoice.installed(face.displayName))
                    }
                    ForEach(families, id: \.self) { Text($0).tag(FontChoice.installed($0)) }
                }
                .labelsHidden()
                .frame(maxWidth: 220, alignment: .trailing)
                Button(LocalizedString.string("fonts.choose")) { importing = role }
                    .accessibilityLabel("\(LocalizedString.string("fonts.choose")) \(title)")
                if face != nil {
                    Button(LocalizedString.string("fonts.reset")) { library.remove(role) }
                        .accessibilityLabel(LocalizedString.string("fonts.resetFor", title))
                }
            }
        }
        .animation(reduceMotion ? nil : .paneStandard, value: face)
    }

    private func selection(_ role: FontLibrary.Role) -> Binding<FontChoice> {
        Binding(get: {
            guard let face = library.faces[role] else { return .system }
            return face.file == nil ? .installed(face.displayName) : .imported
        }, set: { choice in
            error = nil
            switch choice {
            case .system: library.remove(role)
            case .imported: break
            case .installed(let family):
                do { try library.selectInstalled(family: family, for: role) }
                catch { self.error = FontLibrary.Failure.unreadable.message }
            }
        })
    }
}

private enum FontChoice: Hashable {
    case system, imported, installed(String)
}

/// Whether other people's purchased cosmetics are drawn.
struct CosmeticSettingsSection: View {
    var preferences: CosmeticPreferences = .shared

    var body: some View {
        Section(LocalizedString.string("cosmetics.section")) {
            ForEach(CosmeticPreferences.Kind.allCases, id: \.self) { kind in
                Toggle(LocalizedString.string("cosmetics.\(kind.rawValue)"), isOn: Binding(
                    get: { preferences.isShown(kind) },
                    set: { preferences.setShown(kind, $0) }))
            }
            Text(LocalizedString.string("cosmetics.note")).font(.caption).foregroundStyle(.secondary)
        }
    }
}
