import SwiftUI

struct ForumView: View {
    @Environment(AppModel.self) private var app
    @State private var forum: ForumModel
    @State private var kind: ThreadListKind = .active
    @State private var composing = false
    @State private var title = ""
    @State private var content = ""
    @State private var tags: Set<UInt64> = []
    init(parent: Channel, service: any DiscordClientService) { _forum = State(initialValue: ForumModel(parent: parent, service: service)) }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(forum.parent.name).font(.title2).textSelection(.enabled)
                Spacer()
                Button("Refresh") { Task { await forum.load(kind) } }.disabled(forum.loading || forum.creating)
                Button("New post") { forum.newDraft(); composing = true }.disabled(forum.details == nil || forum.creating)
            }
            if let topic = forum.parent.topic { Text(topic).foregroundStyle(.secondary).textSelection(.enabled) }
            Picker("Posts", selection: $kind) {
                Text("Active").tag(ThreadListKind.active)
                Text("Archived").tag(ThreadListKind.publicArchive)
            }.pickerStyle(.segmented).disabled(forum.creating)
            if composing { composer }
            if let error = forum.error ?? forum.list.error { Text(error).foregroundStyle(.secondary).textSelection(.enabled) }
            if forum.loading && forum.list.threads.isEmpty { ProgressView("Loading forum…") }
            List(forum.list.threads) { post in
                Button {
                    Task { await app.openThread(post, parent: forum.parent.id, guild: forum.parent.guildID) }
                } label: {
                    Label(post.name, systemImage: "text.bubble").frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                }.buttonStyle(.plain).accessibilityHint("Open forum discussion")
            }
            .overlay {
                if !forum.loading && forum.list.threads.isEmpty && forum.error == nil && forum.list.error == nil {
                    ContentUnavailableView("No posts", systemImage: "text.bubble", description: Text("Start a discussion or check the archive."))
                }
            }
            if forum.list.canLoadMore { Button("Load more") { Task { await forum.list.load() } }.disabled(forum.list.loading) }
            if let notice = forum.list.paginationNotice { Text(notice).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(20).surface(.content)
        .task(id: kind) { await forum.load(kind) }
        .onDisappear { forum.cancel() }
    }
    @ViewBuilder private var composer: some View {
        if let post = forum.created {
            HStack {
                Text("Post created.")
                Button("Open post") { Task { await app.openThread(post, parent: forum.parent.id, guild: forum.parent.guildID) } }
                Button("Done") { composing = false; title = ""; content = ""; tags = [] }
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Post title", text: $title).textFieldStyle(.roundedBorder)
                TextEditor(text: $content).frame(minHeight: 90, maxHeight: 160).accessibilityLabel("First message")
                if let details = forum.details {
                    Text(details.requireTag ? "Select at least one tag" : "Tags (up to 5)").font(.caption).foregroundStyle(.secondary)
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(details.tags) { tag in
                                Toggle(tag.name, isOn: Binding(get: { tags.contains(tag.id) }, set: { if $0 { tags.insert(tag.id) } else { tags.remove(tag.id) } }))
                                    .toggleStyle(.button).disabled(tag.moderated || (!tags.contains(tag.id) && tags.count >= 5))
                                    .help(tag.moderated ? "Moderator tag; unavailable in this composer" : tag.name)
                            }
                        }
                    }
                    HStack {
                        Button("Cancel") { composing = false }
                        Spacer()
                        if forum.creating { ProgressView("Creating post…").controlSize(.small) }
                        Button("Create post") {
                            guard app.selectedChannelID == forum.parent.id else { return }
                            Task { await forum.create(title: title, content: content, tags: tags); if forum.created != nil { kind = .active } }
                        }.disabled(!details.valid(title: title, content: content, selected: tags) || forum.loading)
                    }
                }
            }.disabled(forum.creating)
        }
    }
}
