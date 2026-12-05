import SwiftUI
import AppKit

/// Detail column: translucent reading surface with the AppKit message list and a floating glass composer.
struct ChatView: View {
    @Environment(AppModel.self) private var model
    @State private var overlayHeight: CGFloat = 96
    @State private var topInset: CGFloat = 0
    @State private var actions = RowActions()
    @State private var replyState = ReplyComposerState()
    @State private var editState = EditComposerState()
    @State private var deleting: Message?
    @State private var creatingThread: Message?
    @State private var forwarding: Message?

    var body: some View {
        Group {
            if model.showingFriends {
                FriendsView()
            } else if let forum = model.selectedChannel, forum.kind == .forum {
                ForumView(parent: forum, service: model.service).id(forum.id)
            } else if let gated = model.selectedChannel, model.needsAgeConfirmation(gated) {
                AgeRestrictedChannelView(channel: gated) { model.acknowledgeAgeRestriction(gated.id) }
                    .id(gated.id)
            } else if let channelID = model.selectedChannelID {
                let timeline = model.timeline(for: channelID)
                ZStack(alignment: .bottom) {
                    MessageListView(channelID: channelID, items: timeline.items, revision: timeline.revision, change: timeline.lastChange,
                                    context: rowContext, topInset: topInset, bottomInset: overlayHeight, actions: actions, focus: timeline.focus,
                                    lastReadID: model.lastReadID(for: channelID),
                                    hasUnread: model.selectedChannel?.hasUnread ?? model.selectedPrivateChannel?.hasUnread ?? false,
                                    selectOptions: model.selectOptions(guild: model.selectedChannel?.guildID),
                                    onNearTop: { Task { await timeline.loadOlder() } },
                                    onVisibleNewest: { model.updateAutoReadVisibility(channel: channelID, message: $0, window: $1) })
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(messagesLabel)
                    .overlay(alignment: .top) {
                        if timeline.isLoadingOlder {
                            ProgressView().controlSize(.small).padding(8)
                        }
                    }

                    // The typing indicator floats just above the composer in constant reserved
                    // space, so it never changes the composer position or the list insets.
                    Group {
                        if model.isMessageRequest(channelID) {
                            MessageRequestBar(channelID: channelID)
                        } else {
                            Composer(channelID: channelID, placeholder: placeholder, replyState: replyState, editState: editState)
                                .disabled(timeline.contextTarget != nil)
                                .overlay(alignment: .topLeading) {
                                    ChannelTypingIndicator(channelID: channelID)
                                        .padding(.leading, 12)
                                        .offset(y: -LayoutMetrics.typingIndicatorHeight - 4)
                                }
                        }
                    }
                    .padding(.horizontal, LayoutMetrics.columnInset)
                    .padding(.bottom, LayoutMetrics.bottomBarInset)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        overlayHeight = $0 + LayoutMetrics.typingIndicatorHeight
                    }
                }
                .confirmationDialog(deleting.map { message in
                    message.author.id == model.currentUser?.id
                        ? LocalizedString.string("chat.timeline.deleteOwnMessageTitle")
                        : LocalizedString.string("chat.timeline.deleteOtherMessageTitle", message.author.displayName)
                } ?? LocalizedString.string("chat.timeline.deleteOwnMessageTitle"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                    Button(LocalizedString.string("chat.common.deleteMessage"), role: .destructive) {
                        guard let message = deleting, model.selectedChannelID == channelID, let user = model.currentUser else { return }
                        deleting = nil
                        Task {
                            if message.author.id == user.id {
                                await timeline.delete(id: message.id, authorID: user.id)
                            } else {
                                await timeline.moderateDelete(id: message.id)
                            }
                        }
                    }
                    Button(LocalizedString.string("chat.common.cancel"), role: .cancel) { deleting = nil }
                } message: { Text(LocalizedString.string("chat.common.thisCannotBeUndone")) }
                .safeAreaInset(edge: .top, spacing: 0) {
                    if let stage = model.selectedChannel, stage.kind == .stage {
                        StagePanel(channel: stage)
                    }
                    if let target = timeline.contextTarget {
                        HStack {
                            if timeline.isLoadingContext { ProgressView().controlSize(.small) }
                            Text(LocalizedString.string("chat.timeline.contextBanner")).font(.caption)
                            Spacer()
                            Button(LocalizedString.string("chat.common.retry")) { Task { await timeline.jump(to: target) } }
                                .disabled(timeline.isLoadingContext)
                            Button(LocalizedString.string("chat.timeline.returnToLatest")) { Task { await timeline.returnToLatest() } }
                        }.padding(8).background(.regularMaterial)
                    }
                    if timeline.isHistoryCapped {
                        Text(LocalizedString.string("chat.timeline.historyLimit", timeline.messageLimit))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(8)
                            .background(.regularMaterial)
                    }
                    if let error = timeline.lastError {
                        GlassStatusBanner(message: error, selectable: true) {
                            Task {
                                if let target = timeline.contextTarget { await timeline.jump(to: target) }
                                else { await timeline.refreshLatest() }
                            }
                        }
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if timeline.hasPendingReactions {
                        ProgressView(LocalizedString.string("chat.timeline.updatingReactions")).controlSize(.small).padding(8)
                            .glassEffect(.regular, in: .capsule).padding(8)
                    }
                }
                .onChange(of: timeline.isLoadingOlder) { model.reevaluateAutoRead() }
                .onChange(of: timeline.isLoaded) { model.reevaluateAutoRead() }
                .onChange(of: timeline.contextTarget) { model.reevaluateAutoRead() }
                .onChange(of: timeline.isLoadingContext) { model.reevaluateAutoRead() }
                .onChange(of: model.selectedChannel?.latestMessageID ?? model.selectedPrivateChannel?.latestMessageID) { model.reevaluateAutoRead() }
                .onDisappear { model.updateAutoReadVisibility(channel: channelID, message: nil) }
                .onAppear {
                    replyState.switchChannel(channelID)
                    editState.switchChannel(channelID)
                    deleting = nil
                    creatingThread = nil
                    let creation = $creatingThread
                    actions.canCreateThread = { [weak model] message in model?.canCreateThread(from: message) == true }
                    actions.componentInteraction = { [weak model, channel = channelID] interaction in
                        guard let model, model.selectedChannelID == channel,
                              interaction.channel == channel else { return }
                        await model.sendComponentInteraction(interaction)
                    }
                    actions.createThread = { [weak model] message in
                        guard model?.canCreateThread(from: message) == true else { return }
                        creation.wrappedValue = message
                    }
                    actions.pollVote = { [weak pollModel = model, weak pollTimeline = timeline, channel = channelID] message, ids in
                        guard let model = pollModel, let timeline = pollTimeline, model.selectedChannelID == channel, message.channelID == channel, let polls = model.service as? any PollClientService else { throw DiscordServiceError.unknownChannel }
                        try await polls.votePoll(channel: channel, message: message.id, answers: ids)
                        guard let baseline = timeline.messages.first(where: { $0.id == message.id }) else { return }
                        let page = try await model.service.messagesAround(channel: channel, message: message.id, limit: 1)
                        guard model.selectedChannelID == channel, model.selectedTimeline === timeline, timeline.messages.first(where: { $0.id == message.id }) == baseline else { return }
                        if let updated = page.first(where: { $0.id == message.id && $0.channelID == channel }) { timeline.receive(updated) }
                    }
                    actions.pollEnd = { [weak pollModel = model, weak pollTimeline = timeline, channel = channelID] message in
                        guard let model = pollModel, let timeline = pollTimeline, model.selectedChannelID == channel, message.channelID == channel, message.author.id == model.currentUser?.id, let polls = model.service as? any PollClientService else { throw DiscordServiceError.unknownChannel }
                        try await polls.endPoll(channel: channel, message: message.id)
                        guard let baseline = timeline.messages.first(where: { $0.id == message.id }) else { return }
                        let page = try await model.service.messagesAround(channel: channel, message: message.id, limit: 1)
                        guard model.selectedChannelID == channel, model.selectedTimeline === timeline, timeline.messages.first(where: { $0.id == message.id }) == baseline else { return }
                        if let updated = page.first(where: { $0.id == message.id && $0.channelID == channel }) { timeline.receive(updated) }
                    }
                    actions.react = { [weak model, weak timeline, channel = channelID] message, reaction in
                        guard let model, let timeline, model.selectedChannelID == channel, message.channelID == channel else { return }
                        Task { await timeline.toggleReaction(message: message.id, reaction: reaction) }
                    }
                    actions.reactionPending = { [weak timeline] message, reaction in timeline?.isReactionPending(message: message.id, reaction: reaction) == true }
                    actions.reactionUsers = { [weak timeline] message, reaction, after in
                        await timeline?.reactionUsers(message: message.id, reaction: reaction, after: after) ?? []
                    }
                    actions.retry = { nonce in Task { await timeline.retry(nonce: nonce) } }
                    actions.reply = { message in replyState.select(message, channelID: channelID) }
                    actions.edit = { message in
                        guard model.selectedChannelID == channelID, message.author.id == model.currentUser?.id else { return }
                        editState.select(message, channelID: channelID)
                    }
                    actions.delete = { message in
                        guard model.selectedChannelID == channelID, message.channelID == channelID,
                              message.author.id == model.currentUser?.id || model.canModerateMessages(in: channelID) else { return }
                        deleting = message
                    }
                    actions.canModerate = { [weak model] message in
                        message.author.id != model?.currentUser?.id && model?.canModerateMessages(in: channelID) == true
                    }
                    actions.canPin = { [weak model] _ in model?.canModerateMessages(in: channelID) == true }
                    actions.pin = { message, pinned in
                        guard model.selectedChannelID == channelID, message.channelID == channelID else { return }
                        Task { await model.setPinned(message, pinned: pinned) }
                    }
                    actions.forward = { message in
                        guard model.selectedChannelID == channelID, message.channelID == channelID, message.delivery == .sent else { return }
                        forwarding = message
                    }
                    actions.canPublish = { [weak model] _ in
                        model?.selectedChannel?.kind == .announcement && model?.canModerateMessages(in: channelID) == true
                    }
                    actions.publish = { message in
                        guard model.selectedChannelID == channelID, message.channelID == channelID, message.delivery == .sent else { return }
                        Task { await model.crosspostMessage(message) }
                    }
                    actions.loadProfile = { id in await model.loadProfile(user: id) }
                    actions.liveAuthor = { [weak model] id in model?.liveAuthor(id) }
                    actions.loadBadges = { id in await model.loadUserBadges(id) }
                    actions.loadProfileEffect = { sku in await model.loadProfileEffect(sku) }
                    actions.note = { [weak model] id in model?.note(for: id) }
                    actions.saveNote = { [weak model] id, text in await model?.setUserNote(id, note: text) ?? false }
                }
                .onChange(of: channelID) {
                    replyState.switchChannel(channelID)
                    editState.switchChannel(channelID)
                    deleting = nil
                    creatingThread = nil
                    let creation = $creatingThread
                    actions.canCreateThread = { [weak model] message in model?.canCreateThread(from: message) == true }
                    actions.componentInteraction = { [weak model, channel = channelID] interaction in
                        guard let model, model.selectedChannelID == channel,
                              interaction.channel == channel else { return }
                        await model.sendComponentInteraction(interaction)
                    }
                    actions.createThread = { [weak model] message in
                        guard model?.canCreateThread(from: message) == true else { return }
                        creation.wrappedValue = message
                    }
                    actions.pollVote = { [weak pollModel = model, weak pollTimeline = timeline, channel = channelID] message, ids in
                        guard let model = pollModel, let timeline = pollTimeline, model.selectedChannelID == channel, message.channelID == channel, let polls = model.service as? any PollClientService else { throw DiscordServiceError.unknownChannel }
                        try await polls.votePoll(channel: channel, message: message.id, answers: ids)
                        guard let baseline = timeline.messages.first(where: { $0.id == message.id }) else { return }
                        let page = try await model.service.messagesAround(channel: channel, message: message.id, limit: 1)
                        guard model.selectedChannelID == channel, model.selectedTimeline === timeline, timeline.messages.first(where: { $0.id == message.id }) == baseline else { return }
                        if let updated = page.first(where: { $0.id == message.id && $0.channelID == channel }) { timeline.receive(updated) }
                    }
                    actions.pollEnd = { [weak pollModel = model, weak pollTimeline = timeline, channel = channelID] message in
                        guard let model = pollModel, let timeline = pollTimeline, model.selectedChannelID == channel, message.channelID == channel, message.author.id == model.currentUser?.id, let polls = model.service as? any PollClientService else { throw DiscordServiceError.unknownChannel }
                        try await polls.endPoll(channel: channel, message: message.id)
                        guard let baseline = timeline.messages.first(where: { $0.id == message.id }) else { return }
                        let page = try await model.service.messagesAround(channel: channel, message: message.id, limit: 1)
                        guard model.selectedChannelID == channel, model.selectedTimeline === timeline, timeline.messages.first(where: { $0.id == message.id }) == baseline else { return }
                        if let updated = page.first(where: { $0.id == message.id && $0.channelID == channel }) { timeline.receive(updated) }
                    }
                    actions.react = { [weak model, weak timeline, channel = channelID] message, reaction in
                        guard let model, let timeline, model.selectedChannelID == channel, message.channelID == channel else { return }
                        Task { await timeline.toggleReaction(message: message.id, reaction: reaction) }
                    }
                    actions.reactionPending = { [weak timeline] message, reaction in timeline?.isReactionPending(message: message.id, reaction: reaction) == true }
                    actions.reactionUsers = { [weak timeline] message, reaction, after in
                        await timeline?.reactionUsers(message: message.id, reaction: reaction, after: after) ?? []
                    }
                    actions.retry = { nonce in Task { await timeline.retry(nonce: nonce) } }
                    actions.reply = { message in replyState.select(message, channelID: channelID) }
                    actions.edit = { message in
                        guard model.selectedChannelID == channelID, message.author.id == model.currentUser?.id else { return }
                        editState.select(message, channelID: channelID)
                    }
                    actions.delete = { message in
                        guard model.selectedChannelID == channelID, message.channelID == channelID,
                              message.author.id == model.currentUser?.id || model.canModerateMessages(in: channelID) else { return }
                        deleting = message
                    }
                    actions.canModerate = { [weak model] message in
                        message.author.id != model?.currentUser?.id && model?.canModerateMessages(in: channelID) == true
                    }
                    actions.canPin = { [weak model] _ in model?.canModerateMessages(in: channelID) == true }
                    actions.pin = { message, pinned in
                        guard model.selectedChannelID == channelID, message.channelID == channelID else { return }
                        Task { await model.setPinned(message, pinned: pinned) }
                    }
                    actions.forward = { message in
                        guard model.selectedChannelID == channelID, message.channelID == channelID, message.delivery == .sent else { return }
                        forwarding = message
                    }
                    actions.canPublish = { [weak model] _ in
                        model?.selectedChannel?.kind == .announcement && model?.canModerateMessages(in: channelID) == true
                    }
                    actions.publish = { message in
                        guard model.selectedChannelID == channelID, message.channelID == channelID, message.delivery == .sent else { return }
                        Task { await model.crosspostMessage(message) }
                    }
                    actions.loadProfile = { id in await model.loadProfile(user: id) }
                    actions.liveAuthor = { [weak model] id in model?.liveAuthor(id) }
                    actions.loadBadges = { id in await model.loadUserBadges(id) }
                    actions.loadProfileEffect = { sku in await model.loadProfileEffect(sku) }
                    actions.note = { [weak model] id in model?.note(for: id) }
                    actions.saveNote = { [weak model] id, text in await model?.setUserNote(id, note: text) ?? false }
                }
            } else {
                ContentUnavailableView(LocalizedString.string("chat.timeline.noChannelTitle"), systemImage: "bubble.left.and.bubble.right", description: Text(LocalizedString.string("chat.timeline.noChannelDetail")))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Channel name and topic live in a glass pill in the toolbar (same style and height as
        // the action group on the right) instead of bare title text over the messages.
        .toolbar {
            ToolbarItem(placement: .navigation) { ChannelHeaderPill() }
        }
        .toolbar(removing: .title)
        // Reading surface: translucent, but much less so than the sidebar.
        .surface(.content)
        .sheet(item: $creatingThread) { message in ThreadCreationView(message: message) }
        .sheet(item: $forwarding) { message in ForwardPickerView(message: message) }
        .onChange(of: model.currentUser?.id) { _, user in if user == nil { creatingThread = nil; forwarding = nil } }
    }

    private var placeholder: String {
        if let channel = model.selectedChannel { return LocalizedString.string("chat.composer.placeholderChannel", channel.name) }
        if let dm = model.selectedPrivateChannel {
            return LocalizedString.string("chat.composer.placeholderDirect", dm.isGroup ? dm.displayName : "@" + dm.displayName)
        }
        return LocalizedString.string("chat.composer.placeholder")
    }

    /// Names the scrolling message region for VoiceOver; the rows inside keep their own elements.
    private var messagesLabel: String {
        if let channel = model.selectedChannel { return LocalizedString.string("chat.timeline.messagesLabelChannel", channel.name) }
        if let dm = model.selectedPrivateChannel { return LocalizedString.string("chat.timeline.messagesLabelDirect", dm.displayName) }
        return LocalizedString.string("chat.timeline.messagesLabel")
    }

    private var rowContext: RowContext {
        let members = model.currentMembers
        var colors: [Snowflake: UInt32] = [:]
        var names: [Snowflake: String] = [:]
        for member in members {
            if let color = member.colorRole?.color { colors[member.id] = color }
            if let nick = member.nickname { names[member.id] = nick }
        }
        return RowContext(density: model.appearance.density, accent: model.appearance.accent, meID: model.currentUser?.id, roleColors: colors, displayNames: names,
                          display: MessageDisplayPreferences(model.userSettings), developerMode: model.developerMode)
    }
}

/// Reads typing state in its own body, so a typing event redraws only the indicator and
/// not the chat view that rebuilds the row context and feeds the message table.
private struct ChannelTypingIndicator: View {
    @Environment(AppModel.self) private var model
    var channelID: Snowflake
    var body: some View { TypingIndicator(users: model.typingUsers[channelID] ?? []) }
}

/// Stands in for the composer while a one-to-one DM is still a message request: the
/// conversation is readable, but replying waits for an accept or a block.
private struct MessageRequestBar: View {
    @Environment(AppModel.self) private var model
    var channelID: Snowflake
    @State private var pending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let sender = model.selectedPrivateChannel?.recipients.first {
                Text(LocalizedString.string("chat.request.prompt", sender.displayName))
                    .font(.callout)
                    .lineLimit(2)
            }
            HStack(spacing: 8) {
                Button(LocalizedString.string("chat.request.accept")) { accept() }
                Button(LocalizedString.string("chat.request.block"), role: .destructive) { block() }
                if pending { ProgressView().controlSize(.small) }
                Spacer()
            }
            if let error = model.requestError {
                Text(error).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: LayoutMetrics.rowRadius, style: .continuous))
        .disabled(pending)
    }

    private func accept() {
        pending = true
        Task {
            _ = await model.acceptMessageRequest(channelID)
            pending = false
        }
    }

    private func block() {
        pending = true
        Task {
            _ = await model.blockMessageRequest(channelID)
            pending = false
        }
    }
}

/// Floating Liquid Glass composer. The field and the send button are sibling glass shapes
/// in one GlassEffectContainer so the send button morphs out of the capsule.
struct Composer: View {
    @Environment(AppModel.self) private var model
    var channelID: Snowflake
    var placeholder: String
    var replyState: ReplyComposerState
    var editState: EditComposerState
    @State private var draft = ""
    @State private var input = ComposerInput()
    @State private var attachmentDraft = AttachmentDraftStore()
    @State private var picker: NSOpenPanel?
    @State private var pickerToken = UUID()
    @State private var stagingTask: Task<Void, Never>?
    @State private var isEnqueuing = false
    @State private var creatingPoll = false
    @State private var showsEmojiPicker = false
    @State private var autocomplete = ComposerAutocompleteModel()
    @State private var slash = SlashCommandModel()
    /// The form a command with required options opened, or nil when no form is showing.
    @State private var slashForm: SlashCommandForm?
    @State private var loadingCommands = false
    /// Server emoji for `:name:` autocomplete. The picker popover owns its own instance.
    @State private var emojiAutocomplete = EmojiPickerModel()
    @FocusState private var focused: Bool
    @Namespace private var glass

    private var canSend: Bool {
        // Slowmode gates new messages only; editing an existing message is not rate limited.
        let slowmodeBlocked = editState.message == nil && model.slowmodeRemaining(for: channelID) > 0
        return !isEnqueuing && !attachmentDraft.isLoading && !slowmodeBlocked
            && (ComposerInput.canSubmit(activeText, saving: editState.saving)
                || (editState.message == nil && !attachmentDraft.attachments.isEmpty))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if editState.message == nil { attachmentBar }
            if editState.message != nil {
                HStack {
                    Text(LocalizedString.string("chat.composer.editing")).font(.caption.weight(.semibold))
                    Spacer()
                    Button(LocalizedString.string("chat.common.cancel")) { editState.cancel() }.controlSize(.small)
                }.padding(.horizontal, 14)
            } else if let reply = replyState.reply {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(LocalizedString.string("chat.composer.replyingTo", reply.author.displayName)).font(.caption.weight(.semibold))
                        Text(reply.excerpt.isEmpty && reply.hasMedia ? LocalizedString.string("chat.composer.attachmentPreview") : SpoilerParser.preview(reply.excerpt, mayBeTruncated: true).replacingOccurrences(of: "\n", with: " "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button { replyState.cancel() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).help(LocalizedString.string("chat.composer.cancelReply")).accessibilityLabel(LocalizedString.string("chat.composer.cancelReply"))
                }.padding(.horizontal, 14)
            }
            if autocomplete.isVisible { suggestionList }
            if slash.isVisible { slashCommandList }
            if let notice = model.interactionNotice, notice.channel == channelID { noticeBanner(notice) }
            slowmodeHint
        GlassEffectContainer(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                HStack(alignment: .bottom, spacing: 8) {
                    Button(action: chooseAttachments) {
                        Image(systemName: "plus.circle.fill").font(.system(size: 17))
                            .foregroundStyle(.secondary)
                            .frame(width: LayoutMetrics.control, height: LayoutMetrics.control)
                    }
                    .buttonStyle(.plain)
                    .disabled(editState.message != nil || attachmentDraft.isLoading || isEnqueuing)
                    .help(LocalizedString.string("chat.composer.attachHelp"))
                    .accessibilityLabel(LocalizedString.string("chat.composer.attachLabel"))
                    .accessibilityHint(LocalizedString.string("chat.composer.attachHint"))
                    if model.service is any PollClientService, editState.message == nil {
                        Button { creatingPoll = true } label: { Image(systemName: "chart.bar.doc.horizontal").frame(width: LayoutMetrics.control, height: LayoutMetrics.control) }
                            .buttonStyle(.plain).help(LocalizedString.string("chat.composer.createPoll")).accessibilityLabel(LocalizedString.string("chat.composer.createPoll"))
                    }
                    TextField(placeholder, text: activeDraft, selection: activeSelection, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14.5))
                        .lineLimit(1...6)
                        .focused($focused)
                        .disabled(editState.saving || isEnqueuing)
                        .padding(.vertical, 10)
                        .accessibilityLabel(placeholder)
                        .accessibilityHint(LocalizedString.string("chat.composer.fieldHint"))
                        .onKeyPress(.return, phases: .down) { press in
                            switch ComposerInput.returnAction(
                                modifiers: press.modifiers,
                                hasMarkedText: (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true,
                                saving: editState.saving
                            ) {
                            case .native: return .ignored
                            case .newline:
                                input.insertNewline(compose: &draft, edit: &editState.draft,
                                                    editing: editState.message != nil, context: inputContext)
                            case .submit:
                                // A visible suggestion owns Return, so Enter never sends a half-typed mention.
                                if slash.isVisible { acceptSlashCommand() }
                                else if autocomplete.isVisible { acceptSuggestion() }
                                else { send() }
                            }
                            return .handled
                        }
                        .onKeyPress(.upArrow) {
                            if slash.isVisible { slash.move(-1); return .handled }
                            guard autocomplete.isVisible else { return .ignored }
                            autocomplete.move(-1)
                            return .handled
                        }
                        .onKeyPress(.downArrow) {
                            if slash.isVisible { slash.move(1); return .handled }
                            guard autocomplete.isVisible else { return .ignored }
                            autocomplete.move(1)
                            return .handled
                        }
                        .onKeyPress(.tab) {
                            if slash.isVisible { acceptSlashCommand(); return .handled }
                            guard autocomplete.isVisible else { return .ignored }
                            acceptSuggestion()
                            return .handled
                        }
                        .onKeyPress(.escape) {
                            if slash.isVisible { slash.dismiss(); return .handled }
                            guard autocomplete.isVisible else { return .ignored }
                            autocomplete.dismiss()
                            return .handled
                        }
                        .onChange(of: activeText) { refreshAutocomplete() }
                        .onChange(of: caretOffset) { refreshAutocomplete() }
                        .onSubmit(send)
                    ComposerIcon(symbol: "gift", help: LocalizedString.string("chat.composer.gift"))
                    Button { showsEmojiPicker.toggle() } label: {
                        Image(systemName: "face.smiling")
                            .font(.system(size: 17))
                            .foregroundStyle(.secondary)
                            .frame(width: LayoutMetrics.control, height: LayoutMetrics.control)
                    }
                    .buttonStyle(.plain)
                    .disabled(editState.saving || isEnqueuing)
                    .help(LocalizedString.string("chat.composer.emoji"))
                    .accessibilityLabel(LocalizedString.string("chat.composer.emoji"))
                    .accessibilityHint(LocalizedString.string("chat.composer.emojiHint"))
                    .popover(isPresented: $showsEmojiPicker, arrowEdge: .bottom) {
                        EmojiPickerView(guild: model.selectedChannel?.guildID,
                                        onEmoji: insertEmoji,
                                        onSticker: sendSticker,
                                        onUnicodeEmoji: insertUnicodeEmoji,
                                        onConvertLinks: convertEmojiLinks,
                                        canConvertLinks: EmojiLinkConversion.convert(activeText) != nil)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .frame(minHeight: LayoutMetrics.bottomBarHeight)
                .glassEffect(.regular, in: .rect(cornerRadius: LayoutMetrics.bottomBarHeight / 2))
                .glassEffectID("field", in: glass)

                if canSend {
                    Button(action: send) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: LayoutMetrics.bottomBarHeight, height: LayoutMetrics.bottomBarHeight)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.tint(model.appearance.accent.color).interactive(), in: .circle)
                    .glassEffectID("send", in: glass)
                    .help(LocalizedString.string("chat.composer.sendHelp"))
                    .accessibilityLabel(LocalizedString.string("chat.composer.sendLabel"))
                    .accessibilityHint(LocalizedString.string("chat.composer.sendHint"))
                }
            }
            .animation(.smooth(duration: 0.25), value: canSend)
        }
        }
        .sheet(isPresented: $creatingPoll) {
            PollComposerView { draft in
                guard model.selectedChannelID == channelID, let polls = model.service as? any PollClientService else { throw DiscordServiceError.unknownChannel }
                try await polls.createPoll(channel: channelID, draft: draft)
                guard model.selectedChannelID == channelID else { return }
                await model.timeline(for: channelID).refreshLatest()
            }
        }
        .sheet(item: $slashForm) { form in
            SlashCommandFormView(form: form, submit: { values in
                let body = await model.invokeApplicationCommand(form.command, guild: model.selectedChannel?.guildID,
                                                                channel: channelID, options: values)
                guard body != nil else { return model.commandError ?? LocalizedString.string("chat.composer.commandFailed") }
                input.reset()
                draft = ""
                return nil
            }, suggest: { focused, value in
                await model.autocompleteApplicationCommand(form.command, guild: model.selectedChannel?.guildID,
                                                           channel: channelID, options: form.values(),
                                                           focused: focused, value: value)
            })
        }
        .sheet(item: Binding(get: { model.modalForm }, set: { if $0 == nil { model.dismissModal() } })) { form in
            ModalFormView(form: form)
        }
        .onChange(of: editState.generation) { input.reset(); if editState.message != nil { focused = true } }
        .onChange(of: replyState.generation) { if replyState.reply != nil { focused = true } }
        .onChange(of: draft) { _, value in
            model.setDraft(value, for: channelID)
            guard editState.message == nil, !value.isEmpty,
                  model.selectedChannelID == channelID, model.selectedTimeline?.contextTarget == nil else { return }
            Task { await model.sendTyping(channel: channelID) }
        }
        .onKeyPress(.escape) {
            if editState.message != nil { editState.cancel(); return .handled }
            guard replyState.reply != nil else { return .ignored }
            replyState.cancel()
            return .handled
        }
        .onAppear {
            attachmentDraft.selectChannel(String(channelID))
            draft = model.draft(for: channelID)
            focused = true
        }
        .onDisappear { discardAttachmentDraft() }
        .onChange(of: channelID) {
            creatingPoll = false
            discardAttachmentDraft()
            attachmentDraft.selectChannel(String(channelID))
            input.reset()
            draft = model.draft(for: channelID)
            focused = true
        }
    }

    @ViewBuilder private var attachmentBar: some View {
        if attachmentDraft.isLoading { ProgressView(LocalizedString.string("chat.composer.preparingAttachments")).controlSize(.small).padding(.horizontal, 14) }
        ForEach(attachmentDraft.attachments) { file in
            HStack {
                Label(file.filename, systemImage: "doc").lineLimit(1)
                Text(ByteCountFormatter.string(fromByteCount: Int64(file.data.count), countStyle: .file)).foregroundStyle(.secondary)
                Spacer()
                Button { attachmentDraft.remove(id: file.id) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).accessibilityLabel(LocalizedString.string("chat.composer.removeAttachment", file.filename))
            }.font(.caption).padding(.horizontal, 14)
        }
        if let failure = attachmentDraft.failure {
            Text(attachmentError(failure)).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14)
        }
    }
    private func attachmentError(_ failure: AttachmentDraftStore.Failure) -> String {
        switch failure {
        case .tooManyFiles: LocalizedString.string("chat.composer.attachmentTooMany")
        case .fileTooLarge: LocalizedString.string("chat.composer.attachmentTooLarge")
        case .totalTooLarge: LocalizedString.string("chat.composer.attachmentTotalTooLarge")
        case .duplicate: LocalizedString.string("chat.composer.attachmentDuplicate")
        case .invalidURL, .unreadable: LocalizedString.string("chat.composer.attachmentUnreadable")
        }
    }
    private func discardAttachmentDraft() {
        pickerToken = UUID(); picker?.cancel(nil); picker = nil
        stagingTask?.cancel(); stagingTask = nil
        attachmentDraft.selectChannel(nil)
        isEnqueuing = false
    }
    private func chooseAttachments() {
        guard editState.message == nil, !isEnqueuing, model.selectedTimeline?.contextTarget == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false; panel.canChooseFiles = true; panel.allowsMultipleSelection = true
        panel.prompt = LocalizedString.string("chat.composer.attachPrompt")
        let channel = channelID
        let token = UUID(); pickerToken = token; picker = panel
        panel.begin { response in
            Task { @MainActor in
                guard pickerToken == token, model.selectedChannelID == channel, attachmentDraft.channelID == String(channel) else { return }
                picker = nil
                guard response == .OK else { return }
                let urls = panel.urls
                stagingTask = Task { await attachmentDraft.stage(urls) }
            }
        }
    }

    private var inputContext: String {
        "\(channelID):\(editState.message?.id.description ?? "compose"):\(editState.generation)"
    }

    private var activeText: String { editState.message == nil ? draft : editState.draft }

    private var activeDraft: Binding<String> {
        Binding(get: { activeText }, set: { value in
            input.reset()
            if editState.message == nil { draft = value } else { editState.draft = value }
        })
    }

    private var activeSelection: Binding<TextSelection?> {
        let context = inputContext
        return Binding(get: { input.selection(in: activeText, context: inputContext) }, set: {
            // Ignore selection writes from a previous channel or edit session.
            guard inputContext == context else { return }
            input.select($0, in: activeText, context: context)
        })
    }

    /// The command answer the client renders itself, because the gateway never delivers an
    /// ephemeral message.
    private func noticeBanner(_ notice: InteractionNotice) -> some View {
        HStack(spacing: 10) {
            Image(systemName: notice.ephemeral ? "eye.slash" : "info.circle")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(notice.text)
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if notice.ephemeral {
                    Text(LocalizedString.string("chat.composer.ephemeralNotice")).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Button { model.dismissInteractionNotice() } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .help(LocalizedString.string("chat.composer.dismiss"))
                .accessibilityLabel(LocalizedString.string("chat.composer.dismissNotice"))
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .accessibilityElement(children: .contain)
    }

    /// Slowmode countdown above the composer. Ticks once a second while a cooldown is active.
    @ViewBuilder private var slowmodeHint: some View {
        if editState.message == nil, model.slowmodeSeconds(for: channelID) > 0 {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = model.slowmodeRemaining(for: channelID, now: context.date)
                if remaining > 0 {
                    Label(LocalizedString.string("chat.composer.slowmode", remaining), systemImage: "hourglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 14)
                        .accessibilityLabel(LocalizedString.string("chat.composer.slowmodeLabel"))
                        .accessibilityValue(LocalizedString.string("chat.composer.slowmodeRemaining", remaining))
                }
            }
        }
    }

    private func send() {
        guard canSend else { return }
        if let message = editState.message, let user = model.currentUser, model.selectedChannelID == channelID {
            let text = editState.draft
            let generation = editState.generation
            editState.saving = true
            Task {
                let success = await model.timeline(for: channelID).edit(id: message.id, content: text, authorID: user.id)
                if editState.generation == generation {
                    editState.saving = false
                    if success { editState.cancel() }
                }
            }
            return
        }
        let text = draft
        let timeline = model.timeline(for: channelID)
        guard let author = model.currentUser else { return }
        let files = attachmentDraft.attachments.map { MessageUpload(filename: $0.filename, data: $0.data) }
        let owner = pickerToken
        let fileIDs = attachmentDraft.attachments.map(\.id)
        isEnqueuing = true
        let token = replyState.generation
        let replyID = replyState.reply?.messageID
        Task {
            let success = await timeline.send(text, author: author, replyTo: replyID, files: files,
                                              ttsAllowed: model.userSettings?.enableTtsCommand ?? true, onEnqueued: {
                guard pickerToken == owner, model.selectedChannelID == channelID else { return }
                isEnqueuing = false
                guard draft == text, attachmentDraft.attachments.map(\.id) == fileIDs else { return }
                input.reset(); draft = ""; attachmentDraft.clear()
            })
            if pickerToken == owner { isEnqueuing = false }
            if success {
                replyState.complete(generation: token, channelID: channelID)
                model.noteSent(to: channelID)
            }
        }
    }

    private func insertEmoji(_ emoji: CustomEmoji) {
        guard emoji.available else { return }
        input.insert(emoji.token, compose: &draft, edit: &editState.draft,
                     editing: editState.message != nil, context: inputContext)
        focused = true
    }

    private func insertUnicodeEmoji(_ character: String) {
        input.insert(character, compose: &draft, edit: &editState.draft,
                     editing: editState.message != nil, context: inputContext)
        focused = true
    }

    /// The caret as a UTF-16 offset, or nil when the stored selection belongs to another buffer.
    private var caretOffset: Int? {
        guard let selection = input.selection(in: activeText, context: inputContext),
              case let .selection(range) = selection.indices else { return nil }
        return range.lowerBound.utf16Offset(in: activeText)
    }

    private func refreshAutocomplete() {
        // Editing an existing message has no autocomplete; the draft is the only source.
        guard editState.message == nil else { autocomplete.dismiss(); slash.dismiss(); return }
        let caret = caretOffset ?? activeText.utf16.count
        refreshSlashCommands(caret: caret)
        let token = ComposerAutocomplete.token(in: activeText, caret: caret)
        // Emoji names come from the guild, so load them only when a `:` token appears.
        if token?.kind == .emoji {
            let guild = model.selectedChannel?.guildID
            emojiAutocomplete.load(guild: guild, service: model.service,
                                   revision: guild.map { model.emojiRevisions[$0] ?? 0 } ?? 0)
        }
        autocomplete.update(text: activeText, caret: caret,
                            members: model.currentMembers, channels: model.mentionableChannels,
                            roles: model.mentionableRoles, emojis: emojiAutocomplete.emojis)
    }

    /// A leading slash opens the command list. The commands come from the guild cache, so
    /// the first slash of a session loads them once and the list fills in when they arrive.
    private func refreshSlashCommands(caret: Int) {
        guard SlashCommandAutocomplete.token(in: activeText, caret: caret) != nil else {
            slash.dismiss()
            return
        }
        let guild = model.selectedChannel?.guildID
        let commands = model.applicationCommands(channel: channelID)
        guard commands.isEmpty else {
            slash.update(text: activeText, caret: caret, commands: commands)
            return
        }
        guard !loadingCommands else { return }
        loadingCommands = true
        Task {
            await model.loadApplicationCommands(channel: channelID, guild: guild)
            loadingCommands = false
            guard model.selectedChannelID == channelID else { return }
            slash.update(text: activeText, caret: caretOffset ?? activeText.utf16.count,
                         commands: model.applicationCommands(channel: channelID))
        }
    }

    /// Inserts `/name ` and then either opens the form for its required options or sends it.
    private func acceptSlashCommand() {
        guard let accepted = slash.accept() else { return }
        input.replace(accepted.start..<accepted.end, with: accepted.insert,
                      compose: &draft, edit: &editState.draft,
                      editing: editState.message != nil, context: inputContext)
        focused = true
        switch SlashCommandChoice.of(accepted.command) {
        case .form(let command): slashForm = SlashCommandForm(command: command)
        case .invoke(let command): Task { await runCommand(command, options: []) }
        }
    }

    /// Sends one command and clears the composer. The model keeps the part of the answer the
    /// gateway will not deliver.
    private func runCommand(_ command: ApplicationCommand, options: [CommandOptionValue]) async {
        let body = await model.invokeApplicationCommand(command, guild: model.selectedChannel?.guildID,
                                                        channel: channelID, options: options)
        guard body != nil, model.selectedChannelID == channelID else { return }
        input.reset()
        draft = ""
    }

    private var slashCommandList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(slash.suggestions.enumerated()), id: \.element.id) { index, command in
                Button {
                    slash.select(index)
                    acceptSlashCommand()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "terminal")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                        Text("/\(command.name)")
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                        Text(command.description)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(index == slash.selected ? Color.accentColor.opacity(0.18) : .clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(LocalizedString.string("chat.composer.commandLabel", command.name, command.description))
            }
        }
        .frame(maxWidth: 340, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 12))
    }

    private func accessibilityLabel(for suggestion: ComposerSuggestion) -> String {
        switch suggestion.kind {
        case .member: LocalizedString.string("chat.composer.mentionSuggestion", suggestion.title)
        case .role: LocalizedString.string("chat.composer.roleSuggestion", suggestion.title)
        case .channel: LocalizedString.string("chat.composer.channelSuggestion", suggestion.title)
        case .emoji: LocalizedString.string("chat.composer.emojiSuggestion", suggestion.title)
        }
    }

    private func acceptSuggestion() {
        guard let accepted = autocomplete.accept() else { return }
        input.replace(accepted.start..<accepted.end, with: accepted.insert,
                      compose: &draft, edit: &editState.draft,
                      editing: editState.message != nil, context: inputContext)
        focused = true
    }

    private var suggestionList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(autocomplete.suggestions.enumerated()), id: \.element.id) { index, suggestion in
                Button { acceptSuggestion() } label: {
                    HStack(spacing: 8) {
                        if suggestion.kind == .member {
                            AvatarView(user: User(id: 0, username: suggestion.title, displayName: suggestion.title,
                                                  avatarHue: 0, status: .unknown, avatarURL: suggestion.avatarURL),
                                       size: 18)
                        } else if suggestion.kind == .emoji, let url = suggestion.avatarURL {
                            MediaImage(url: url, size: 18, initials: "")
                                .frame(width: 18, height: 18)
                        } else if let preview = suggestion.preview {
                            Text(preview)
                                .font(.system(size: 14))
                                .frame(width: 18, height: 18)
                        } else {
                            Image(systemName: suggestion.symbol)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 18, height: 18)
                        }
                        Text(suggestion.title)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(suggestion.color.map { Color(rgb: $0) } ?? .primary)
                            .lineLimit(1)
                        if let subtitle = suggestion.subtitle {
                            Text(subtitle).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(index == autocomplete.selected ? Color.accentColor.opacity(0.18) : .clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(accessibilityLabel(for: suggestion))
            }
        }
        .frame(maxWidth: 340, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 12))
    }

    private func convertEmojiLinks() {
        guard let converted = EmojiLinkConversion.convert(activeText) else { return }
        activeDraft.wrappedValue = converted
        focused = true
    }

    private func sendSticker(_ sticker: Sticker) {
        guard editState.message == nil, model.selectedChannelID == channelID, let author = model.currentUser else { return }
        let timeline = model.timeline(for: channelID)
        Task { _ = await timeline.sendSticker(sticker, author: author) }
    }
}

private struct ComposerIcon: View {
    var symbol: String
    var help: String
    @State private var hovering = false
    var body: some View {
        Button {} label: {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(hovering ? .primary : .secondary)
                .frame(width: LayoutMetrics.control, height: LayoutMetrics.control)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(true)
        .onHover { hovering = $0 }
        .help(LocalizedString.string("chat.composer.unavailable", help))
        .accessibilityLabel(help)
    }
}

struct TypingIndicator: View {
    var users: [User]
    /// Last non-empty list, so the text stays put while the indicator fades out.
    @State private var shown: [User] = []
    var body: some View {
        // Always laid out at the same size; only opacity animates.
        HStack(spacing: 6) {
            TypingDots()
            Text(label).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
        }
        .onAppear { if !users.isEmpty { shown = users } }
        .onChange(of: users) { if !users.isEmpty { shown = users } }
        .frame(height: 16)
        .padding(.horizontal, 8)
        .padding(.vertical, 1)
        // Floats over scrolled content above the composer, so it gets a small glass pill.
        .glassEffect(.regular, in: .capsule)
        .opacity(users.isEmpty ? 0 : 1)
        .animation(.easeInOut(duration: 0.2), value: users.isEmpty)
        .allowsHitTesting(false)
        .accessibilityHidden(users.isEmpty)
        .accessibilityLabel(Text(label))
    }
    private var label: AttributedString {
        let names = shown.map(\.displayName)
        let text: String
        switch names.count {
        case 1: text = LocalizedString.string("chat.typing.one", names[0])
        case 2: text = LocalizedString.string("chat.typing.two", names[0], names[1])
        case 0: text = " "
        default: text = LocalizedString.string("chat.typing.several")
        }
        var result = AttributedString(text)
        // The names keep their emphasis wherever the format placed them.
        for name in names {
            guard let range = result.range(of: name) else { continue }
            result[range].font = .system(size: 11.5, weight: .semibold)
        }
        return result
    }
}

private struct TypingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.5) {
                ForEach(0..<3) { i in
                    Circle().frame(width: 4.5, height: 4.5)
                        .opacity(reduceMotion ? 0.7 : 0.35 + 0.65 * max(0, sin((t * 5) - Double(i) * 0.9)))
                }
            }
            .foregroundStyle(.secondary)
        }
    }
}

/// Toolbar pill: channel icon + name + one-line topic, or DM avatar + name + status.
/// Text cross-fades on channel switch; the pill width animates instead of jumping.
struct ChannelHeaderPill: View {
    @Environment(AppModel.self) private var model
    @State private var showsTopic = false
    @State private var renamingGroup = false
    @State private var groupName = ""
    @State private var confirmingLeave = false
    @State private var following: Channel?
    @State private var showingActivities = false
    @State private var managingRecipients: GroupDMRecipientsTarget?

    var body: some View {
        ZStack(alignment: .leading) {
            content
                .id(model.selectedChannelID)
                .transition(.opacity)
        }
        .animation(.smooth(duration: 0.22), value: model.selectedChannelID)
        .padding(.horizontal, 10)
        .frame(height: 36)
        .glassEffect(.regular, in: .capsule)
        .frame(maxWidth: 420, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
        .contentShape(Rectangle())
        .onTapGesture { if topic != nil { showsTopic = true } }
        .contextMenu {
            if let dm = model.selectedPrivateChannel {
                if model.isRinging(dm.id) {
                    Button(LocalizedString.string("chat.header.stopRinging"), systemImage: "phone.down") {
                        Task { await model.stopRinging(dm.id) }
                    }
                } else {
                    Button(LocalizedString.string("chat.header.startCall"), systemImage: "phone") {
                        model.joinCall(dm.id)
                        Task {
                            await model.ringCall(dm.id,
                                                  recipient: dm.isGroup ? nil : dm.recipients.first?.id)
                        }
                    }
                }
            }
            if let dm = model.selectedPrivateChannel, dm.isGroup {
                Button(LocalizedString.string("chat.header.renameGroup"), systemImage: "pencil") {
                    groupName = dm.name ?? ""
                    renamingGroup = true
                }
                Button(LocalizedString.string("chat.recipients.menuItem"), systemImage: "person.2.badge.gearshape") {
                    managingRecipients = GroupDMRecipientsTarget(id: dm.id)
                }
                Button(LocalizedString.string("chat.header.leaveGroup"), systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                    confirmingLeave = true
                }
            }
            if let channel = model.selectedChannel, channel.kind == .announcement,
               model.canModerateMessages(in: channel.id) {
                Button(LocalizedString.string("chat.header.follow"), systemImage: "megaphone") { following = channel }
            }
            if let channel = model.selectedChannel, channel.kind.isMessageable {
                Button(LocalizedString.string("activities.menuItem"), systemImage: "app.badge") {
                    showingActivities = true
                }
            }
        }
        .sheet(item: $following) { channel in FollowAnnouncementView(channel: channel) }
        .sheet(item: $managingRecipients) { target in GroupDMRecipientsView(channel: target.id) }
        .sheet(isPresented: $showingActivities) {
            if let channel = model.selectedChannel { ActivitiesView(channel: channel.id) }
        }
        .sheet(isPresented: $renamingGroup) {
            VStack(alignment: .leading, spacing: 12) {
                Text(LocalizedString.string("chat.header.renameGroupTitle")).font(.headline)
                TextField(LocalizedString.string("chat.header.groupNameField"), text: $groupName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(saveGroupName)
                HStack {
                    Spacer()
                    Button(LocalizedString.string("chat.common.cancel")) { renamingGroup = false }.keyboardShortcut(.cancelAction)
                    Button(LocalizedString.string("chat.common.save")) { saveGroupName() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(groupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(18)
            .frame(width: 340)
        }
        .confirmationDialog(LocalizedString.string("chat.header.leaveGroupTitle"), isPresented: $confirmingLeave, titleVisibility: .visible) {
            if let dm = model.selectedPrivateChannel, dm.isGroup {
                Button(LocalizedString.string("chat.header.leaveGroup"), role: .destructive) {
                    Task { await model.leaveConversation(dm.id) }
                }
            }
            Button(LocalizedString.string("chat.common.cancel"), role: .cancel) {}
        } message: {
            Text(LocalizedString.string("chat.header.leaveGroupDetail"))
        }
        .popover(isPresented: $showsTopic, arrowEdge: .bottom) {
            if let topic {
                Text(topic).font(.callout).textSelection(.enabled).padding(14).frame(maxWidth: 360, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .help(topic ?? "")
        .accessibilityElement(children: .combine)
    }

    private func saveGroupName() {
        let value = groupName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, let dm = model.selectedPrivateChannel, dm.isGroup else { return }
        renamingGroup = false
        Task { _ = await model.editGroupDM(dm.id, name: value) }
    }

    private var topic: String? {
        model.selectedChannel?.topic.flatMap { $0.isEmpty ? nil : $0 }
    }

    @ViewBuilder private var content: some View {
        if let channel = model.selectedChannel {
            HStack(spacing: 8) {
                Image(systemName: channel.kind.symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 0) {
                    Text(channel.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    if let topic {
                        Text(topic).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                }
            }
        } else if let dm = model.selectedPrivateChannel {
            HStack(spacing: 8) {
                if let user = dm.recipients.first, !dm.isGroup {
                    AvatarView(user: user, size: 22, showsStatus: true)
                } else {
                    Image(systemName: "person.2.fill").font(.system(size: 13)).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(dm.displayName).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(dm.isGroup ? LocalizedString.string("chat.header.memberCount", dm.recipients.count + 1) : (dm.recipients.first?.status.label ?? ""))
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        } else {
            Text("PaneCord").font(.system(size: 13, weight: .semibold))
        }
    }
}

@MainActor @Observable
final class ReplyComposerState {
    private(set) var channelID: Snowflake?
    private(set) var reply: ReplyPreview?
    private(set) var generation = 0

    func switchChannel(_ channelID: Snowflake) {
        guard self.channelID != channelID else { return }
        self.channelID = channelID
        cancel()
    }
    func select(_ message: Message, channelID: Snowflake) {
        guard self.channelID == channelID, message.channelID == channelID, message.delivery == .sent else { return }
        reply = ReplyPreview(messageID: message.id, author: message.author, excerpt: message.content, hasMedia: !message.attachments.isEmpty || !message.embeds.isEmpty || !message.stickers.isEmpty)
        generation += 1
    }
    func cancel() { reply = nil; generation += 1 }
    func complete(generation: Int, channelID: Snowflake) {
        guard self.channelID == channelID, self.generation == generation else { return }
        cancel()
    }
}

@MainActor @Observable
final class EditComposerState {
    private(set) var channelID: Snowflake?
    private(set) var message: Message?
    var draft = ""
    var saving = false
    private(set) var generation = 0
    func switchChannel(_ channelID: Snowflake) {
        guard self.channelID != channelID else { return }
        self.channelID = channelID
        cancel()
    }
    func select(_ message: Message, channelID: Snowflake) {
        guard self.channelID == channelID, message.channelID == channelID, message.delivery == .sent else { return }
        self.message = message
        draft = message.content
        saving = false
        generation += 1
    }
    func cancel() { message = nil; draft = ""; saving = false; generation += 1 }
}
