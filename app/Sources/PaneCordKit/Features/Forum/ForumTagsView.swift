import SwiftUI

/// Edits the tag set of one existing forum post. Moderator-only tags are locked for members
/// without moderation rights, matching the composer and the core.
struct ForumTagsSheet: View {
    let post: Channel
    let tags: [ForumTag]
    let canModerate: Bool
    let onSave: @MainActor (Set<UInt64>) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<UInt64>
    @State private var saving = false
    @State private var failure: String?

    init(post: Channel, tags: [ForumTag], canModerate: Bool, onSave: @escaping @MainActor (Set<UInt64>) async -> Bool) {
        self.post = post
        self.tags = tags
        self.canModerate = canModerate
        self.onSave = onSave
        _selected = State(initialValue: Set(post.appliedTags))
    }

    private var changed: Bool { selected.sorted() != post.appliedTags.sorted() }
    private var canSave: Bool { changed && selected.count <= 5 && !saving }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(LocalizedString.string("forum.tags.heading", post.name)).font(.headline).lineLimit(2)
            Text(LocalizedString.string("forum.tags.hint"))
                .font(.caption).foregroundStyle(.secondary)
            SheetScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(tags) { tag in
                        Toggle(isOn: Binding(get: { selected.contains(tag.id) },
                                             set: { on in if on { selected.insert(tag.id) } else { selected.remove(tag.id) } })) {
                            ForumTagChip(tag: tag)
                        }
                        .toggleStyle(.checkbox)
                        .disabled((tag.moderated && !canModerate) || (!selected.contains(tag.id) && selected.count >= 5))
                        .help(tag.moderated && !canModerate ? LocalizedString.string("forum.tags.moderatedHelp") : tag.name)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 180)
            if let failure { Text(failure).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
            HStack {
                Text("\(selected.count) of 5").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(LocalizedString.string("common.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(LocalizedString.string("settings.common.save")) {
                    saving = true; failure = nil
                    Task {
                        let ok = await onSave(selected)
                        saving = false
                        if ok { dismiss() } else { failure = "The tags were not saved. Check the post list before trying again." }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
        }
        .padding(16)
        .frame(width: 380)
        .disabled(saving)
    }
}
