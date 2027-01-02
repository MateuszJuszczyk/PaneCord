import SwiftUI
import UniformTypeIdentifiers

/// One editable row in the tag manager. `id` is nil for a tag that has not been saved yet,
/// which is how the sheet tells an addition from a rename.
struct ForumTagRow: Identifiable, Equatable {
    let id: UUID
    var tagID: UInt64?
    var name: String
    var moderated: Bool
    /// The raw emoji field: empty for no emoji, all digits for a custom emoji id, anything
    /// else for a unicode emoji. `ForumTagRules.parseEmoji` reads it.
    var emoji: String

    init(tagID: UInt64?, name: String, moderated: Bool, emoji: String = "") {
        self.id = UUID()
        self.tagID = tagID
        self.name = name
        self.moderated = moderated
        self.emoji = emoji
    }

    /// The draft this row would send. A malformed emoji field is dropped here and reported by
    /// `ForumTagRules.validate`, so the row stays editable while the member fixes it.
    var draft: ForumTagDraft {
        let parsed = try? ForumTagRules.parseEmoji(emoji)
        switch parsed {
        case .custom(let id):
            return ForumTagDraft(id: tagID, name: name, moderated: moderated, emojiID: id)
        case .unicode(let name):
            return ForumTagDraft(id: tagID, name: name, moderated: moderated, emojiName: name)
        case nil:
            return ForumTagDraft(id: tagID, name: name, moderated: moderated)
        }
    }
}

/// A tag's emoji, as the chip and the pickers show it: the unicode glyph, or the custom
/// emoji's image. A custom emoji that has not loaded yet leaves the space blank rather than
/// showing a placeholder box, so the chip does not jump.
struct ForumTagEmojiView: View {
    let emoji: ForumTagEmoji
    var size: CGFloat = 12

    var body: some View {
        switch emoji {
        case .unicode(let name):
            Text(name).font(.system(size: size))
        case .custom:
            AsyncImage(url: emoji.imageURL) { image in
                image.resizable().scaledToFit()
            } placeholder: {
                Color.clear
            }
            .frame(width: size, height: size)
        }
    }
}

/// A tag's emoji and name, side by side. The emoji is decorative — the name carries the
/// meaning — so it is hidden from the accessibility tree.
struct ForumTagChip: View {
    let tag: ForumTag

    var body: some View {
        HStack(spacing: 3) {
            if let emoji = tag.emoji {
                ForumTagEmojiView(emoji: emoji)
                    .accessibilityHidden(true)
            }
            Text(tag.name)
        }
    }
}

/// The tags of one post.
struct ForumPostTags: View {
    let tags: [ForumTag]

    var body: some View {
        WrapLayout(spacing: 6) {
            ForEach(tags) { tag in
                ForumTagChip(tag: tag)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.primary.opacity(0.08), in: Capsule())
            }
        }
        .font(.caption)
    }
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
    /// The row being dragged, by id. Nil when no drag is in flight.
    @State private var dragging: UUID?

    init(tags: [ForumTag], onSave: @escaping @MainActor ([ForumTagDraft]) async -> Bool) {
        self.tags = tags
        self.onSave = onSave
        _rows = State(initialValue: tags.map {
            ForumTagRow(tagID: $0.id, name: $0.name, moderated: $0.moderated,
                        emoji: $0.emoji?.fieldText ?? "")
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
                SheetScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(Array($rows.enumerated()), id: \.element.id) { index, $row in
                            self.row($row, at: index)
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

    private func row(_ row: Binding<ForumTagRow>, at index: Int) -> some View {
        HStack(spacing: 8) {
            // Discord has no per-tag route, so the order of the rows is the order of the
            // tags. The grip reorders by drag; the chevrons stay so the same move is
            // reachable from the keyboard.
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .frame(width: 12)
                .help(LocalizedString.string("forum.tags.dragHandle"))
                .accessibilityLabel(LocalizedString.string("forum.tags.dragHandle"))
                .onDrag {
                    dragging = row.wrappedValue.id
                    return NSItemProvider(object: row.wrappedValue.id.uuidString as NSString)
                }
            VStack(spacing: 0) {
                Button {
                    rows = ForumTagOrder.move(rows, from: index, to: index - 1)
                } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(.plainHand)
                .disabled(saving || !ForumTagOrder.canMove(index, in: rows.count, up: true))
                .help(LocalizedString.string("forum.tags.moveUp"))
                .accessibilityLabel(LocalizedString.string("forum.tags.moveUp"))
                Button {
                    rows = ForumTagOrder.move(rows, from: index, to: index + 1)
                } label: {
                    Image(systemName: "chevron.down")
                }
                .buttonStyle(.plainHand)
                .disabled(saving || !ForumTagOrder.canMove(index, in: rows.count, up: false))
                .help(LocalizedString.string("forum.tags.moveDown"))
                .accessibilityLabel(LocalizedString.string("forum.tags.moveDown"))
            }
            .font(.system(size: 9))
            .frame(width: 12)
            TextField(LocalizedString.string("forum.tags.emojiField"), text: row.emoji)
                .textFieldStyle(.roundedBorder)
                .frame(width: 56)
                .help(LocalizedString.string("forum.tags.emojiHelp"))
                .accessibilityLabel(LocalizedString.string("forum.tags.emojiField"))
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
            .buttonStyle(.plainHand)
            .controlSize(.small)
            .disabled(saving)
            .help(LocalizedString.string("forum.tags.remove"))
        }
        .onDrop(of: [.text], delegate: ForumTagDrop(
            target: index,
            rows: $rows,
            dragging: $dragging,
            isEnabled: !saving
        ))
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

/// Reorders the tag rows when a dragged grip is released over another row. The move is
/// applied on drop rather than on hover, so the list does not shuffle under the pointer.
private struct ForumTagDrop: DropDelegate {
    let target: Int
    @Binding var rows: [ForumTagRow]
    @Binding var dragging: UUID?
    let isEnabled: Bool

    func validateDrop(info: DropInfo) -> Bool {
        guard isEnabled, let dragging else { return false }
        return rows.firstIndex { $0.id == dragging } != target
    }

    func performDrop(info: DropInfo) -> Bool {
        defer { dragging = nil }
        guard isEnabled, let dragging else { return false }
        let moved = ForumTagOrder.move(rows, id: dragging, to: target)
        guard moved != rows else { return false }
        rows = moved
        return true
    }

    func dropExited(info: DropInfo) {}
}
