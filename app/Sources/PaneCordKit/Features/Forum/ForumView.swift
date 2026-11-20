import SwiftUI

struct ForumView: View {
    @Environment(AppModel.self) private var app
    @State private var forum: ForumModel
    @State private var kind: ThreadListKind = .active
    @State private var composing = false
    @State private var title = ""
    @State private var content = ""
    @State private var tags: Set<UInt64> = []
    @State private var retagging: Channel?
    @State private var managingTags = false
    /// Read once per channel, because the answer needs the core and a view body cannot await.
    @State private var canManageTags = false
    @State private var attachments = AttachmentDraftStore()
    @State private var importing = false
    init(parent: Channel, service: any DiscordClientService) { _forum = State(initialValue: ForumModel(parent: parent, service: service)) }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(forum.parent.name).font(.title2).textSelection(.enabled)
                Spacer()
                Button(LocalizedString.string("common.refresh")) { Task { await forum.load(kind) } }.disabled(forum.loading || forum.creating)
                Button(LocalizedString.string("forum.tags.manage")) { managingTags = true }
                    .disabled(forum.details == nil || forum.creating || !canManageTags)
                    .help(LocalizedString.string("forum.tags.manageHelp"))
                Button(LocalizedString.string("forum.newPost")) { forum.newDraft(); composing = true }.disabled(forum.details == nil || forum.creating)
            }
            if let topic = forum.parent.topic { Text(topic).foregroundStyle(.secondary).textSelection(.enabled) }
            Picker("Posts", selection: $kind) {
                Text(LocalizedString.string("forum.list.active")).tag(ThreadListKind.active)
                Text(LocalizedString.string("forum.list.archived")).tag(ThreadListKind.publicArchive)
            }.pickerStyle(.segmented).disabled(forum.creating)
            if let details = forum.details, !details.tags.isEmpty { tagFilter(details.tags) }
            if composing { composer }
            if let error = forum.error ?? forum.list.error { Text(error).foregroundStyle(.secondary).textSelection(.enabled) }
            if forum.loading && forum.list.threads.isEmpty { ProgressView(LocalizedString.string("forum.loading")) }
            List(forum.visibleThreads) { post in
                Button {
                    Task { await app.openThread(post, parent: forum.parent.id, guild: forum.parent.guildID) }
                } label: {
                    Label(post.name, systemImage: "text.bubble").frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                }.buttonStyle(.plain).accessibilityHint("Open forum discussion")
                    .contextMenu {
                        Button(LocalizedString.string("forum.tags.open")) { retagging = post }
                            .disabled(forum.details == nil || forum.creating)
                    }
            }
            .overlay {
                if !forum.loading && forum.visibleThreads.isEmpty && forum.error == nil && forum.list.error == nil {
                    if forum.isFiltering {
                        ContentUnavailableView(LocalizedString.string("forum.empty.noMatchTitle"), systemImage: "tag.slash", description: Text(LocalizedString.string("forum.empty.noMatchBody")))
                    } else {
                        ContentUnavailableView(LocalizedString.string("forum.empty.noPostsTitle"), systemImage: "text.bubble", description: Text(LocalizedString.string("forum.empty.noPostsBody")))
                    }
                }
            }
            if forum.list.canLoadMore { Button(LocalizedString.string("common.loadMore")) { Task { await forum.list.load() } }.disabled(forum.list.loading) }
            if let notice = forum.list.paginationNotice { Text(notice).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(20).surface(.content)
        .task(id: kind) { await forum.load(kind) }
        .task(id: forum.parent.id) { canManageTags = await app.canManageForumTags(channel: forum.parent.id) }
        .onDisappear { forum.cancel() }
        .sheet(item: $retagging) { post in
            ForumTagsSheet(post: post, tags: forum.details?.tags ?? []) { tags in
                await forum.setTags(post, tags: tags)
            }
        }
        .sheet(isPresented: $managingTags) {
            ForumTagManagementSheet(tags: forum.details?.tags ?? []) { drafts in
                await forum.replaceTags(drafts)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task { await attachments.stage(urls) }
        }
    }
    @ViewBuilder private func tagFilter(_ tags: [ForumTag]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(tags) { tag in
                    let on = forum.filter.selected.contains(tag.id)
                    Button {
                        forum.toggleTag(tag.id)
                    } label: {
                        ForumTagChip(tag: tag)
                            .font(.caption)
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(on ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.12), in: Capsule())
                            .overlay(Capsule().strokeBorder(on ? Color.accentColor : Color.clear, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tag.name)
                    .accessibilityValue(on ? "Selected" : "Not selected")
                    .accessibilityHint("Filters the post list by this tag")
                }
                if forum.isFiltering {
                    Button(LocalizedString.string("common.clear")) { forum.clearTags() }
                        .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                        .accessibilityHint("Shows every post again")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(LocalizedString.string("forum.filterByTag"))
    }
    @ViewBuilder private var composer: some View {
        if let post = forum.created {
            HStack {
                Text(LocalizedString.string("forum.post.created"))
                Button(LocalizedString.string("forum.openPost")) { Task { await app.openThread(post, parent: forum.parent.id, guild: forum.parent.guildID) } }
                Button(LocalizedString.string("common.done")) { composing = false; title = ""; content = ""; tags = [] }
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                TextField(LocalizedString.string("forum.postTitle"), text: $title).textFieldStyle(.roundedBorder)
                TextEditor(text: $content).frame(minHeight: 90, maxHeight: 160).accessibilityLabel(LocalizedString.string("forum.firstMessage"))
                if let details = forum.details {
                    Text(details.requireTag ? "Select at least one tag" : "Tags (up to 5)").font(.caption).foregroundStyle(.secondary)
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(details.tags) { tag in
                                Toggle(isOn: Binding(get: { tags.contains(tag.id) }, set: { if $0 { tags.insert(tag.id) } else { tags.remove(tag.id) } })) {
                                    ForumTagChip(tag: tag)
                                }
                                    .toggleStyle(.button).disabled(tag.moderated || (!tags.contains(tag.id) && tags.count >= 5))
                                    .help(tag.moderated ? "Moderator tag; unavailable in this composer" : tag.name)
                            }
                        }
                    }
                    HStack {
                        Button(LocalizedString.string("forum.attach")) { importing = true }
                            .controlSize(.small)
                            .disabled(attachments.isLoading || attachments.attachments.count >= AttachmentDraftStore.maximumFiles)
                        if attachments.isLoading { ProgressView().controlSize(.small) }
                        Spacer()
                    }
                    if !attachments.attachments.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(attachments.attachments) { file in
                                HStack(spacing: 6) {
                                    Image(systemName: "paperclip").font(.caption)
                                    Text(file.filename).font(.caption).lineLimit(1)
                                    Button {
                                        attachments.remove(id: file.id)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill").font(.caption)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(LocalizedString.string("forum.removeAttachment", file.filename))
                                }
                            }
                        }
                    }
                    if let failure = attachments.failure {
                        Text(Self.failureText(failure)).font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button(LocalizedString.string("common.cancel")) { composing = false; attachments.clear() }
                        Spacer()
                        if forum.creating { ProgressView(LocalizedString.string("forum.creating")).controlSize(.small) }
                        Button(LocalizedString.string("forum.createPost")) {
                            guard app.selectedChannelID == forum.parent.id else { return }
                            let files = attachments.attachments.map { MessageUpload(filename: $0.filename, data: $0.data) }
                            Task {
                                await forum.create(title: title, content: content, tags: tags, files: files)
                                if forum.created != nil { kind = .active; attachments.clear() }
                            }
                        }.disabled(!canCreate(details) || forum.loading)
                    }
                }
            }.disabled(forum.creating)
        }
    }
    /// A post needs a title and either text or a file, plus the tag rules the forum sets.
    private func canCreate(_ details: ForumDetails) -> Bool {
        if attachments.attachments.isEmpty {
            return details.valid(title: title, content: content, selected: tags)
        }
        return details.valid(title: title, content: content.isEmpty ? "x" : content, selected: tags)
    }
    private static func failureText(_ failure: AttachmentDraftStore.Failure) -> String {
        switch failure {
        case .tooManyFiles: "At most \(AttachmentDraftStore.maximumFiles) files."
        case .fileTooLarge: "A file may be at most 8 MB."
        case .totalTooLarge: "The files together may be at most 9 MB."
        case .duplicate: "That file is already attached."
        case .invalidURL: "That file cannot be read."
        case .unreadable: "That file could not be opened."
        }
    }
}
