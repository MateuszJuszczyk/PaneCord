import SwiftUI
import UniformTypeIdentifiers

/// Import and reset the fonts used for message text and code.
struct FontSettingsSection: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var library: FontLibrary = .shared
    @State private var importing: FontLibrary.Role?
    @State private var error: String?

    var body: some View {
        Section(LocalizedString.string("fonts.section")) {
            ForEach(FontLibrary.Role.allCases) { role in row(role) }
            Text(LocalizedString.string("fonts.note")).font(.caption).foregroundStyle(.secondary)
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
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
                Text(face?.displayName ?? LocalizedString.string("fonts.system"))
                    .font(face.map { .custom($0.postScriptName, fixedSize: 13) } ?? .system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .contentTransition(.opacity)
                Button(LocalizedString.string("fonts.choose")) { importing = role }
                    .accessibilityLabel(LocalizedString.string("fonts.chooseFor", title))
                if face != nil {
                    Button(LocalizedString.string("fonts.reset")) { library.remove(role) }
                        .accessibilityLabel(LocalizedString.string("fonts.resetFor", title))
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: face)
    }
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
