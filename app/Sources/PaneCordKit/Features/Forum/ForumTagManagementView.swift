import SwiftUI

/// One editable row in the tag manager. `id` is nil for a tag that has not been saved yet,
/// which is how the sheet tells an addition from a rename.
struct ForumTagRow: Identifiable, Equatable {
    let id: UUID
    var tagID: UInt64?
    var name: String
    var moderated: Bool

    init(tagID: UInt64?, name: String, moderated: Bool) {
        self.id = UUID()
        self.tagID = tagID
        self.name = name
        self.moderated = moderated
    }

    var draft: ForumTagDraft { ForumTagDraft(id: tagID, name: name, moderated: moderated) }
}

/// Replaces a forum channel's whole tag set: rename, reorder, add, delete and mark a tag
/// moderator-only. Discord has no per-tag route, so every edit is one save.
struct ForumTagManagementSheet: View {
    @Environment(\.dismiss) private var dismiss
    let tags: [ForumTag]
    let onSave: @MainActor ([ForumTagDraft]) async -> Bool
    @State private var rows: [ForumTagRow]
    @State private var saving = false
    @State private var draftError: String?

    init(tags: [ForumTag], onSave: @escaping @MainActor ([ForumTagDraft]) async -> Bool) {
        self.tags = tags
        self.onSave = onSave
        _rows = State(initialValue: tags.map {
            ForumTagRow(tagID: $0.id, name: $0.name, moderated: $0.moderated)
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("forum.tags.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("forum.tags.done")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Divider()
            if rows.isEmpty {
                Text(LocalizedString.string("forum.tags.empty"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach($rows) { $row in
                            self.row($row)
                        }
                    }
                }
                .frame(height: 260)
            }
            HStack(spacing: 8) {
                Button(LocalizedString.string("forum.tags.add"), systemImage: "plus") {
                    rows.append(ForumTagRow(tagID: nil, name: "", moderated: false))
                }
                .controlSize(.small)
                .disabled(rows.count >= ForumTagRules.maxTags || saving)
                Spacer()
                Text(LocalizedString.string("forum.tags.count", rows.count, ForumTagRules.maxTags))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let message = draftError {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(LocalizedString.string("forum.tags.cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(saving
                       ? LocalizedString.string("forum.tags.saving")
                       : LocalizedString.string("forum.tags.save")) { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving)
            }
        }
        .padding(16)
        .frame(width: 460)
    }

    private func row(_ row: Binding<ForumTagRow>) -> some View {
        HStack(spacing: 8) {
            TextField(LocalizedString.string("forum.tags.nameField"), text: row.name)
                .textFieldStyle(.roundedBorder)
            Toggle(LocalizedString.string("forum.tags.moderated"), isOn: row.moderated)
                .toggleStyle(.checkbox)
                .help(LocalizedString.string("forum.tags.moderatedHelp"))
            Button {
                let id = row.wrappedValue.id
                rows.removeAll { $0.id == id }
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.plain)
            .controlSize(.small)
            .disabled(saving)
            .help(LocalizedString.string("forum.tags.remove"))
        }
    }

    private func save() {
        let drafts: [ForumTagDraft]
        do {
            drafts = try ForumTagRules.validate(rows.map(\.draft))
        } catch let failure as ForumTagRules.Failure {
            draftError = failure.message
            return
        } catch {
            draftError = ServiceErrorMessage.text(error)
            return
        }
        draftError = nil
        saving = true
        Task {
            let saved = await onSave(drafts)
            saving = false
            if saved { dismiss() }
        }
    }
}
