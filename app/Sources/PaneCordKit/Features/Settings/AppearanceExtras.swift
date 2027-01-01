import AppKit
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

/// The cosmetics this Mac draws for chosen users instead of the ones Discord reports.
struct LocalCosmeticsSettingsSection: View {
    @Environment(AppModel.self) private var model
    var store: LocalCosmeticsStore = .shared
    @State private var editing: LocalCosmeticsDraft?

    var body: some View {
        Section(LocalizedString.string("localCosmetics.section")) {
            ForEach(store.overrides.keys.sorted(), id: \.self) { row($0) }
            HStack {
                Button(LocalizedString.string("localCosmetics.add")) { editing = LocalCosmeticsDraft() }
                    .disabled(store.lastError != nil)
                Button(LocalizedString.string("localCosmetics.reveal")) {
                    if let file = store.fileForEditing() { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                }
                Button(LocalizedString.string("localCosmetics.reload")) { store.reload() }
            }
            .sheet(item: $editing) { LocalCosmeticsEditor(draft: $0, store: store) }
            if let error = store.lastError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            Text(LocalizedString.string("localCosmetics.note")).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func row(_ id: Snowflake) -> some View {
        let user = model.knownUser(id)
        let name = user?.displayName ?? String(id)
        let slots = store.activeSlots(for: id)
        return LabeledContent {
            HStack(spacing: 8) {
                Button(LocalizedString.string("localCosmetics.edit")) {
                    // Edit what the file says now, or saving would undo changes made there by hand.
                    guard store.reload(), let value = store.overrides[id] else { return }
                    editing = LocalCosmeticsDraft(editing: id, value: value)
                }
                .accessibilityLabel("\(LocalizedString.string("localCosmetics.edit")) \(name)")
                Button(LocalizedString.string("localCosmetics.remove"), role: .destructive) { store.remove(for: id) }
                    .accessibilityLabel("\(LocalizedString.string("localCosmetics.remove")) \(name)")
            }
            .disabled(store.lastError != nil)
        } label: {
            HStack(spacing: 10) {
                if let user { AvatarView(user: user, size: 28) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                    Text(slots.isEmpty ? LocalizedString.string("localCosmetics.missing")
                                       : slots.map(\.title).joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
