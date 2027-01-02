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
    @State private var renaming: Channel?
    @State private var deleting: Channel?
    @State private var managingTags = false
    /// Read once per channel, because the answer needs the core and a view body cannot await.
    @State private var canManageTags = false
    @State private var attachments = AttachmentDraftStore()
    @State private var importing = false
    init(parent: Channel, service: any DiscordClientService) { _forum = State(initialValue: ForumModel(parent: parent, service: service)) }
    private var posts: [Channel] { kind == forum.list.kind ? forum.visibleThreads : [] }
    private var canLoadMore: Bool { kind == forum.list.kind && forum.list.canLoadMore }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    modePicker.fixedSize()
                    Spacer(minLength: 0)
                    headerActions.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .trailing, spacing: 8) {
                    modePicker
                    headerActions
                }
            }
            if let details = forum.details, !details.tags.isEmpty { tagFilter(details.tags).transition(.paneBanner) }
            if composing { composer.transition(.opacity.combined(with: .move(edge: .top))).paneMotion(value: forum.created?.id, duration: 0.18) }
            if let error = forum.error ?? forum.list.error, !showsMediaFailure { Text(error).foregroundStyle(.secondary).textSelection(.enabled).transition(.opacity) }
            let display = MessageDisplayPreferences(app.userSettings)
            Group {
                if isMedia { mediaGrid(display) } else { postList(display) }
            }
            .overlay {
                // Loading lives in the overlay over the (still empty) list, so the list
                // keeps its full height instead of jumping down and back up around it.
                if forum.loading && posts.isEmpty {
                    ProgressView(LocalizedString.string("forum.loading")).transition(.opacity)
                } else if showsMediaFailure {
                    ContentUnavailableView {
                        Label(LocalizedString.string("media.error.title"), systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(forum.error ?? forum.list.error ?? "")
                    } actions: {
                        Button(LocalizedString.string("common.retry")) { Task { await forum.load(kind) } }
                    }
                    .transition(.opacity)
                } else if !forum.list.loading && posts.isEmpty && forum.error == nil && forum.list.error == nil {
                    if forum.isFiltering {
                        ContentUnavailableView(LocalizedString.string("forum.empty.noMatchTitle"), systemImage: "tag.slash",
                                               description: Text(LocalizedString.string(canLoadMore ? "forum.empty.noMatchLoadedBody" : "forum.empty.noMatchBody")))
                            .transition(.opacity)
                    } else {
                        ContentUnavailableView(LocalizedString.string(isMedia ? "media.empty.title" : "forum.empty.noPostsTitle"),
                                               systemImage: isMedia ? "photo.on.rectangle" : "text.bubble",
                                               description: Text(LocalizedString.string(isMedia ? "media.empty.body" : "forum.empty.noPostsBody")))
                            .transition(.opacity)
                    }
                }
            }
            if canLoadMore {
                HStack {
                    Button(LocalizedString.string("common.loadMore")) { Task { await forum.loadMore(in: kind) } }
                        .disabled(forum.loading || forum.list.loading || forum.creating)
                    if forum.list.loading { ProgressView().controlSize(.small).transition(.opacity) }
                }
                .transition(.opacity)
            }
            if let notice = forum.list.paginationNotice { Text(notice).font(.caption).foregroundStyle(.secondary).transition(.opacity) }
        }
        .paneMotion(value: "\(composing)|\(forum.error ?? "")|\(forum.list.error ?? "")|\(forum.list.paginationNotice ?? "")|\(canLoadMore)|\(forum.loading && posts.isEmpty)|\(forum.details?.tags.isEmpty == false)|\(attachments.attachments.count)|\(forum.isFiltering)", duration: 0.2)
        .padding(Self.margin)
        .task(id: kind) {
            app.attachForum(forum)
            await forum.load(kind)
        }
        .task(id: forum.parent.id) { canManageTags = await app.canManageForumTags(channel: forum.parent.id) }
        .onDisappear { app.detachForum(forum) }
        .sheet(item: $retagging) { post in
            ForumTagsSheet(post: post, tags: forum.details?.tags ?? [], canModerate: forum.canModerateTags) { tags in
                await forum.setTags(post, tags: tags)
            }
        }
        .sheet(item: $renaming) { post in
            ForumRenameSheet(post: post) { await forum.moderate(post, .rename($0), app: app) }
        }
        .confirmationDialog(LocalizedString.string("forum.post.deleteConfirm"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            if let post = deleting {
                Button(LocalizedString.string("forum.post.delete"), role: .destructive) { Task { await forum.moderate(post, .delete, app: app) } }
            }
            Button(LocalizedString.string("common.cancel"), role: .cancel) {}
        } message: { Text(LocalizedString.string("forum.post.deleteDetail")) }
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

    /// Around the page. The scroll bar runs in it, next to the posts.
    private static let margin: CGFloat = 20
    private var isMedia: Bool { forum.parent.kind == .media }
    private var showsMediaFailure: Bool { isMedia && posts.isEmpty && !forum.loading && (forum.error ?? forum.list.error) != nil }

    private func postList(_ display: MessageDisplayPreferences) -> some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(posts) { post in
                    postButton(post) {
                        ForumPostCard(post: post, tags: appliedTags(post),
                                      isPinned: forum.list.pinnedThreadIDs.contains(post.id),
                                      starter: forum.list.starterMessages[post.id], excerpt: excerpt(post), display: display)
                    }
                }
            }
            .padding(.trailing, Self.margin)
        }
        .padding(.trailing, -Self.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The start of the first message, in words.
    private func excerpt(_ post: Channel) -> String {
        guard let starter = forum.list.starterMessages[post.id], !starter.hideContent, !starter.content.isEmpty else { return "" }
        let mentions = app.mentionRefs(in: starter.content, guild: forum.parent.guildID,
                                       known: MessageContentRenderer.mentionTable(starter))
        return MessageContentRenderer.plain(starter.content, mentions: mentions)
    }

    private func mediaGrid(_ display: MessageDisplayPreferences) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 180, maximum: 280), spacing: 10)], alignment: .leading, spacing: 10) {
                ForEach(posts) { post in
                    postButton(post) {
                        MediaPostCard(post: post, tags: appliedTags(post),
                                      isPinned: forum.list.pinnedThreadIDs.contains(post.id),
                                      starter: forum.list.starterMessages[post.id], display: display)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func appliedTags(_ post: Channel) -> [ForumTag] {
        forum.details?.tags.filter { post.appliedTags.contains($0.id) } ?? []
    }

    private func postButton(_ post: Channel, @ViewBuilder label: () -> some View) -> some View {
        Button {
            Task { await app.openThread(post, parent: forum.parent.id, guild: forum.parent.guildID) }
        } label: {
            label()
        }
        .buttonStyle(.plainHand).accessibilityHint(LocalizedString.string("forum.openDiscussionHint"))
        .contextMenu {
            ForumPostMenuItems(forum: forum, post: post, isPinned: forum.list.pinnedThreadIDs.contains(post.id),
                               onRetag: { retagging = post }, onRename: { renaming = post },
                               onDelete: { deleting = post })
        }
    }

    private var modePicker: some View {
        Picker(LocalizedString.string("forum.list.title"), selection: $kind) {
            Text(LocalizedString.string("forum.list.active")).tag(ThreadListKind.active)
            Text(LocalizedString.string("forum.list.archived")).tag(ThreadListKind.publicArchive)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel(LocalizedString.string("forum.list.title"))
        .disabled(forum.creating)
    }

    private var headerActions: some View {
        HStack(spacing: 8) {
            Button(LocalizedString.string("common.refresh")) { Task { await forum.load(kind) } }
                .disabled(forum.loading || forum.creating)
            if canManageTags {
                Button(LocalizedString.string("forum.tags.manage")) { managingTags = true }
                    .disabled(forum.details == nil || forum.creating)
                    .help(LocalizedString.string("forum.tags.manageHelp"))
            }
            let isLocked = app.composerLocks[forum.parent.id] != nil
            Button(LocalizedString.string("forum.newPost")) { forum.newDraft(); composing = true }
                .disabled(forum.details == nil || forum.creating || isLocked)
                .help(isLocked ? LocalizedString.string("forum.newPostDenied") : "")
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
                            .background(on ? AnyShapeStyle(.tint.opacity(0.22)) : AnyShapeStyle(.secondary.opacity(0.12)), in: Capsule())
                            .overlay(Capsule().strokeBorder(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 1))
                    }
                    .buttonStyle(.plainHand)
                    .paneMotion(value: on, duration: 0.15)
                    .accessibilityLabel(tag.name)
                    .accessibilityValue(LocalizedString.string(on ? "forum.tagSelected" : "forum.tagNotSelected"))
                    .accessibilityHint(LocalizedString.string("forum.tagFilterHint"))
                }
                if forum.isFiltering {
                    Button(LocalizedString.string("common.clear")) { forum.clearTags() }
                        .buttonStyle(.plainHand).font(.caption).foregroundStyle(.secondary)
                        .accessibilityHint(LocalizedString.string("forum.showAllPostsHint"))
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
            .transition(.opacity)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                TextField(LocalizedString.string("forum.postTitle"), text: $title).textFieldStyle(.roundedBorder)
                TextEditor(text: $content).frame(minHeight: 90, maxHeight: 160).accessibilityLabel(LocalizedString.string("forum.firstMessage"))
                if let details = forum.details {
                    Text(LocalizedString.string(details.requireTag ? "forum.tags.selectOne" : "forum.tags.upToFive")).font(.caption).foregroundStyle(.secondary)
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(details.tags) { tag in
                                Toggle(isOn: Binding(get: { tags.contains(tag.id) }, set: { if $0 { tags.insert(tag.id) } else { tags.remove(tag.id) } })) {
                                    ForumTagChip(tag: tag)
                                }
                                    .toggleStyle(.button).disabled((tag.moderated && !forum.canModerateTags) || (!tags.contains(tag.id) && tags.count >= 5))
                                    .help(tag.moderated && !forum.canModerateTags ? LocalizedString.string("forum.tags.moderatedHelp") : tag.name)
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
                                    .buttonStyle(.plainHand)
                                    .accessibilityLabel(LocalizedString.string("forum.removeAttachment", file.filename))
                                }
                            }
                        }.transition(.opacity)
                    }
                    if let failure = attachments.failure {
                        Text(Self.failureText(failure)).font(.caption).foregroundStyle(.secondary).transition(.opacity)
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
            return details.valid(title: title, content: content, selected: tags, moderator: forum.canModerateTags)
        }
        return details.valid(title: title, content: content.isEmpty ? "x" : content, selected: tags,
                             moderator: forum.canModerateTags)
    }
    private static func failureText(_ failure: AttachmentDraftStore.Failure) -> String {
        switch failure {
        case .tooManyFiles: LocalizedString.string("chat.composer.attachmentTooMany")
        case .fileTooLarge: LocalizedString.string("chat.composer.attachmentTooLarge")
        case .totalTooLarge: LocalizedString.string("chat.composer.attachmentTotalTooLarge")
        case .duplicate: LocalizedString.string("chat.composer.attachmentDuplicate")
        case .invalidURL, .unreadable: LocalizedString.string("chat.composer.attachmentUnreadable")
        }
    }
}

private struct ForumPostCard: View {
    let post: Channel
    let tags: [ForumTag]
    let isPinned: Bool
    let starter: Message?
    let excerpt: String
    let display: MessageDisplayPreferences

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isPinned ? "pin.fill" : "text.bubble")
                .foregroundStyle(.secondary)
                .frame(width: 16)
                .accessibilityLabel(LocalizedString.string("forum.post.pinned"))
                .accessibilityHidden(!isPinned)
            VStack(alignment: .leading, spacing: 4) {
                Text(post.name).font(.headline).lineLimit(2)
                if !excerpt.isEmpty {
                    Text(excerpt).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                postMetadata
                if !tags.isEmpty { ForumPostTags(tags: tags).padding(.top, 4) }
            }
            Spacer(minLength: 8)
            if let starter, let source = ForumPostPreview.source(starter, display: display, reduceMotion: reduceMotion) {
                let side: CGFloat = 72
                let pixels = max(1, Int((side * displayScale).rounded(.up)))
                let url = MediaPipeline.resized(source.url, width: pixels, height: pixels,
                                                format: source.animated ? nil : "webp", animated: source.animated)
                RemoteImage(request: MediaRequest(url: url, maxPixel: pixels, animated: source.animated),
                            cornerRadius: MediaMetrics.radius)
                    .frame(width: side, height: side)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(LocalizedString.string("chat.attachment.imageFallback"))
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(12)
        // Not `.quaternary`, which turns light over the window's material.
        .background(.primary.opacity(0.05), in: .rect(cornerRadius: LayoutMetrics.rowRadius))
        .contentShape(.rect(cornerRadius: LayoutMetrics.rowRadius))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var postMetadata: some View {
        let latest = post.latestMessageID.flatMap { $0 >= post.id && $0 > 0 ? $0 : nil }
        let reaction = starter?.reactions.max { $0.count < $1.count }.flatMap { $0.count > 0 ? $0 : nil }
        if post.threadReplyCount != nil || latest != nil || reaction != nil {
            WrapLayout(spacing: 8) {
                if let reaction {
                    HStack(spacing: 4) {
                        if let url = reaction.custom?.url {
                            RemoteImage(request: MediaRequest(url: url, maxPixel: 32, animated: false), fill: false, placeholder: .clear)
                                .frame(width: 14, height: 14)
                        } else {
                            EmojiGlyph(emoji: reaction.emoji, size: 14)
                        }
                        Text(reaction.count.localized).contentTransition(.numericText())
                    }
                        .paneMotion(value: reaction.count, duration: 0.15)
                        .monospacedDigit()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.primary.opacity(0.08), in: Capsule())
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(LocalizedString.string("chat.reaction.label",
                                                                   reaction.custom?.name ?? reaction.emoji, reaction.count))
                }
                if let count = post.threadReplyCount {
                    Text(LocalizedString.string("forum.post.replyCount", count.localized))
                }
                if let latest {
                    let date = SnowflakeCodec.date(of: latest).localized(date: .abbreviated, time: .shortened)
                    Text(LocalizedString.string("forum.post.lastActivity", date))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

enum ForumPostPreview {
    /// The first picture of a post that may be shown without revealing a spoiler. With
    /// `videoPosters`, a video attachment counts too: the media proxy renders its first frame.
    static func source(_ starter: Message, display: MessageDisplayPreferences, reduceMotion: Bool,
                       videoPosters: Bool = false) -> (url: URL, animated: Bool, size: CGSize?)? {
        // Components can refer to attachments inside a spoiler container.
        guard !starter.hideContent, !starter.usesComponentsV2 else { return nil }
        if display.showsInlineMedia {
            for attachment in starter.attachments where !attachment.isSpoiler
                && (attachment.isImage || (videoPosters && attachment.kind == .video)) {
                // Only the media proxy can turn a video into a still.
                guard let url = attachment.isImage ? attachment.proxyURL ?? attachment.url : attachment.proxyURL,
                      Self.isAllowedPreview(url) else { continue }
                let size = attachment.width.flatMap { width in
                    attachment.height.map { CGSize(width: width, height: $0) }
                }
                return (url, attachment.isImage && attachment.isAnimated && display.playsGIFs && !reduceMotion, size)
            }
        }
        guard display.showsEmbeds, starter.flags & MessageFlags.suppressEmbeds == 0,
              !SpoilerParser.concealsPreviews(starter.content) else { return nil }
        // An embed can point at the same file as an attachment.
        let hiddenPaths = Set(starter.attachments.lazy
            .filter { $0.isSpoiler || !display.showsInlineMedia }
            .flatMap { [$0.url, $0.proxyURL].compactMap { $0?.path } })
        for embed in starter.embeds {
            let media = embed.images + [embed.image, embed.thumbnail].compactMap { $0 }
            for image in media {
                if let url = image.loadURL, Self.isAllowedPreview(url),
                   !hiddenPaths.contains(url.path), !hiddenPaths.contains(image.url?.path ?? url.path) {
                    let size = image.width.flatMap { width in
                        image.height.map { CGSize(width: width, height: $0) }
                    }
                    return (url, false, size)
                }
            }
        }
        return nil
    }

    private static func isAllowedPreview(_ url: URL) -> Bool {
        MediaPipeline.allowed(url) && !url.lastPathComponent.hasPrefix("SPOILER_")
    }
}
