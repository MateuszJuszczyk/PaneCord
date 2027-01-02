import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Detail column with an AppKit message list above the glass composer.
struct ChatView: View {
    @Environment(\.communityThemePalette) private var themePalette
    @Environment(AppModel.self) private var model
    @State private var actions = RowActions()
    @State private var replyState = ReplyComposerState()
    @State private var editState = EditComposerState()
    @State private var deleting: Message?
    @State private var creatingThread: Message?
    @State private var forwarding: Message?
    @State private var reactingTo: Message?
    /// Whether the reaction picker sends a super reaction instead of a normal one.
    @State private var superReacting = false
    @State private var composerInset: CGFloat = 84
    @State private var distance = MessageListController.Distance()
    /// The newest message when the reader scrolled away from it.
    @State private var leftAt: Snowflake?
    @State private var newestRequest = 0

    var body: some View {
        Group {
            if model.showingPulse {
                PulseView()
            } else if model.showingFriends {
                FriendsView()
            } else if let gated = model.selectedChannel, model.needsAgeConfirmation(gated) {
                AgeRestrictedChannelView(channel: gated) { model.acknowledgeAgeRestriction(gated.id) }
                    .id(gated.id)
            } else if let forum = model.selectedChannel, forum.kind.holdsPosts {
                ForumView(parent: forum, service: model.service).id(forum.id)
            } else if let channelID = model.selectedChannelID {
                let timeline = model.timeline(for: channelID)
                let start = model.channelStart(timeline)
                // Which top banners the safe-area inset is showing, so they slide in and
                // out as one stack instead of pushing the timeline down in a jump.
                let topInsetSignature = "\(model.selectedPrivateChannel.map { $0.id == channelID && (model.voice.channel == $0.id || model.voice.failedChannel == $0.id || model.dmCall(channel: $0.id) != nil) } ?? false)|\(model.selectedChannel?.kind == .stage)|\(timeline.contextTarget ?? 0)|\(timeline.isLoadingContext)|\(timeline.isHistoryCapped)|\(timeline.lastError ?? "")|\(model.isMessageRequest(channelID))"
                ZStack(alignment: .bottom) {
                    MessageListView(channelID: channelID, items: timeline.items.isEmpty ? [] : (start.map { [.start($0)] } ?? []) + timeline.items, revision: timeline.revision, change: timeline.lastChange, appendBase: timeline.tailAppendBase,
                                    context: rowContext, topInset: 0, bottomInset: composerInset, actions: actions, focus: timeline.focus, focusSource: timeline,
                                    editing: editState.message?.id, editReveal: editState.reveals,
                                    lastReadID: model.lastReadID(for: channelID),
                                    hasUnread: model.selectedChannel?.hasUnread ?? model.selectedPrivateChannel?.hasUnread ?? false,
                                    selectOptions: model.selectOptions(guild: model.selectedChannel?.guildID),
                                    onNearTop: { Task { await timeline.loadOlder() } },
                                    onVisibleNewest: { model.updateAutoReadVisibility(channel: channelID, message: $0, window: $1) },
                                    newestRequest: newestRequest, onDistance: { next in
                                        if next.isAtNewest { leftAt = nil } else if leftAt == nil { leftAt = timeline.messages.last { $0.delivery == .sent }?.id }
                                        distance = next
                                    })
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(messagesLabel)
                    .overlay(alignment: .top) {
                        if timeline.isLoadingOlder {
                            ProgressView().controlSize(.small).padding(8).transition(.opacity)
                        }
                    }
                    .paneMotion(value: timeline.isLoadingOlder, duration: 0.15)
                    // Blank table while the first page loads reads as an empty channel;
                    // one centered spinner covers the wait without touching row heights.
                    .overlay {
                        if timeline.showsInitialLoading {
                            ProgressView().controlSize(.large)
                                .transition(.opacity)
                                .allowsHitTesting(false)
                        }
                    }
                    .paneMotion(value: timeline.showsInitialLoading, duration: 0.2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .bottomLeading) {
                        if let start, timeline.items.isEmpty, timeline.contextTarget == nil {
                            ChannelStartRow(start: start)
                                .allowsHitTesting(false)
                                .padding(.bottom, composerInset)
                                .transition(.opacity)
                        }
                    }
                    .paneMotion(value: timeline.isLoaded && timeline.items.isEmpty, duration: 0.2)
                    .overlay(alignment: .bottomTrailing) {
                        let fresh = timeline.arrivals(after: leftAt, besides: model.currentUser?.id)
                        if distance.isFar || fresh > 0 || timeline.contextTarget != nil {
                            NewestMessageButton(fresh: fresh) {
                                Task {
                                    if timeline.contextTarget != nil { await timeline.returnToLatest() }
                                    newestRequest += 1
                                }
                            }
                            // Beside the scroll bar.
                            .padding(.trailing, LayoutMetrics.columnInset + 12)
                            .padding(.bottom, composerInset + 4)
                            .transition(.opacity)
                        }
                    }
                    .paneMotion(value: distance, duration: 0.15)
                    .onChange(of: channelID) { distance = .init(); leftAt = nil }

                    VStack(alignment: .leading, spacing: 4) {
                        if model.isMessageRequest(channelID) {
                            MessageRequestBar(channelID: channelID).transition(.opacity)
                        } else {
                            // Reserve the same row while the indicator fades in or out.
                            ChannelTypingIndicator(channelID: channelID)
                                .frame(height: LayoutMetrics.typingIndicatorHeight, alignment: .leading)
                            // An own message can still be edited where nothing new can be written.
                            if let lock = model.composerLocks[channelID], editState.message == nil {
                                ComposerLockBar(lock: lock)
                            } else {
                                Composer(channelID: channelID, placeholder: placeholder, replyState: replyState, editState: editState)
                                    .disabled(!editState.canUseComposer(in: timeline))
                            }
                        }
                    }
                    .transition(.opacity)
                    .paneMotion(value: model.isMessageRequest(channelID), duration: 0.2)
                    .padding(.horizontal, LayoutMetrics.columnInset)
                    .padding(.bottom, LayoutMetrics.bottomBarInset)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        // Keep the newest message comfortably clear of the floating composer pill.
                        let target = max(64, height + 6)
                        if abs(composerInset - target) > 0.5 { composerInset = target }
                    }
                }
                .alert(LocalizedString.string("chat.favoriteGIF.saveFailed"), isPresented: Binding(
                    get: { model.gifFavorites.showSaveError }, set: { model.gifFavorites.showSaveError = $0 }
                )) {
                    Button(LocalizedString.string("chat.favoriteGIF.refresh")) {
                        if let account = model.currentUser?.id { Task { await model.gifFavorites.refresh(account: account) } }
                    }
                    Button(LocalizedString.string("chat.common.cancel"), role: .cancel) {}
                }
                .confirmationDialog(deleting.map { message in
                    message.author.id == model.currentUser?.id
                        ? LocalizedString.string("chat.timeline.deleteOwnMessageTitle")
                        : LocalizedString.string("chat.timeline.deleteOtherMessageTitle", message.author.displayName)
                } ?? LocalizedString.string("chat.timeline.deleteOwnMessageTitle"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                    Button(LocalizedString.string("chat.common.deleteMessage"), role: .destructive) {
                        guard let message = deleting else { return }
                        deleting = nil
                        actions.deleteAtOnce?(message)
                    }
                    Button(LocalizedString.string("chat.common.cancel"), role: .cancel) { deleting = nil }
                } message: { Text(LocalizedString.string("chat.common.thisCannotBeUndone")) }
                .safeAreaInset(edge: .top, spacing: 0) {
                    if let dm = model.selectedPrivateChannel, dm.id == channelID,
                       model.voice.channel == dm.id || model.voice.failedChannel == dm.id || model.dmCall(channel: dm.id) != nil {
                        // Split-view sizing first proposes zero width. At that width
                        // a wrapping device warning would force the entire window taller.
                        ConversationCallView(channel: dm)
                            .frame(minWidth: 240)
                            .id(dm.id)
                            .transition(.paneBanner)
                    }
                    if let stage = model.selectedChannel, stage.kind == .stage {
                        StagePanel(channel: stage).transition(.paneBanner)
                    }
                    if let target = timeline.contextTarget {
                        HStack {
                            if timeline.isLoadingContext { ProgressView().controlSize(.small) }
                            Text(LocalizedString.string("chat.timeline.contextBanner")).font(.caption)
                            Spacer()
                            Button(LocalizedString.string("chat.common.retry")) { Task { await timeline.jump(to: target) } }
                                .disabled(timeline.isLoadingContext)
                            Button(LocalizedString.string("chat.timeline.returnToLatest")) { Task { await timeline.returnToLatest() } }
                        }.padding(8).background(.regularMaterial).transition(.paneBanner)
                    }
                    if timeline.isHistoryCapped {
                        Text(LocalizedString.string("chat.timeline.historyLimit", timeline.messageLimit))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(8)
                            .background(.regularMaterial)
                            .transition(.paneBanner)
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
                .paneMotion(value: topInsetSignature, duration: 0.2)
                .overlay(alignment: .topTrailing) {
                    if timeline.hasPendingReactions {
                        ProgressView(LocalizedString.string("chat.timeline.updatingReactions")).controlSize(.small).padding(8)
                            .glassEffect(.regular, in: .capsule).padding(8)
                            .transition(.opacity)
                    }
                }
                .paneMotion(value: timeline.hasPendingReactions, duration: 0.15)
                .onChange(of: timeline.isLoadingOlder) { model.reevaluateAutoRead() }
                .onChange(of: timeline.isLoaded) { model.reevaluateAutoRead() }
                .onChange(of: timeline.contextTarget) { model.reevaluateAutoRead() }
                .onChange(of: timeline.isLoadingContext) { model.reevaluateAutoRead() }
                .onChange(of: model.selectedChannel?.latestMessageID ?? model.selectedPrivateChannel?.latestMessageID) { model.reevaluateAutoRead() }
                .onDisappear { model.updateAutoReadVisibility(channel: channelID, message: nil) }
                .onChange(of: channelID, initial: true) {
                    // Stored row handlers must not close over ChatView. Its State
                    // owns the very same RowActions, retaining the whole account.
                    let model = self.model
                    let replyState = self.replyState
                    let editState = self.editState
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
                    reactingTo = nil
                    actions.chooseReaction = { [weak model, target = $reactingTo] message in
                        guard model?.selectedChannelID == message.channelID, message.delivery == .sent else { return }
                        target.wrappedValue = message
                    }
                    actions.react = { [weak model, weak timeline = timeline, channel = channelID] message, reaction in
                        guard let model, let timeline, model.selectedChannelID == channel, message.channelID == channel else { return }
                        Task { await timeline.toggleReaction(message: message.id, reaction: reaction) }
                    }
                    actions.reactBurst = { [weak model, weak timeline = timeline, channel = channelID] message, reaction in
                        guard let model, let timeline, model.selectedChannelID == channel, message.channelID == channel else { return }
                        Task { await timeline.toggleReaction(message: message.id, reaction: reaction, burst: true) }
                    }
                    actions.chooseBurstReaction = { [weak model, target = $reactingTo, burst = $superReacting] message in
                        guard model?.selectedChannelID == message.channelID, message.delivery == .sent else { return }
                        burst.wrappedValue = true
                        target.wrappedValue = message
                    }
                    actions.reactionPending = { [weak timeline = timeline] message, reaction in timeline?.isReactionPending(message: message.id, reaction: reaction) == true }
                    actions.reactionUsers = { [weak timeline = timeline] message, reaction, after in
                        await timeline?.reactionUsers(message: message.id, reaction: reaction, after: after) ?? []
                    }
                    actions.retry = { [weak timeline = timeline] nonce in Task { await timeline?.retry(nonce: nonce) } }
                    actions.canReply = { [weak model] in model?.composerLocks[channelID] == nil }
                    actions.reply = { [weak timeline = timeline, weak model] message in
                        guard let timeline, model?.selectedChannelID == channelID else { return }
                        replyState.prepare(message, in: timeline)
                    }
                    actions.editing = editState
                    actions.edit = { [weak model] message in
                        guard let model, model.selectedChannelID == channelID, message.isEditable(by: model.currentUser?.id) else { return }
                        editState.select(message, channelID: channelID)
                    }
                    actions.delete = { [weak model, target = $deleting] message in
                        guard let model, model.selectedChannelID == channelID, message.channelID == channelID,
                              message.author.id == model.currentUser?.id || model.canModerateMessages(in: channelID) else { return }
                        target.wrappedValue = message
                    }
                    actions.deleteAtOnce = { [weak model, weak timeline = timeline, channel = channelID] message in
                        guard let model, let timeline, let user = model.currentUser,
                              model.selectedChannelID == channel, message.channelID == channel else { return }
                        if message.author.id == user.id {
                            Task { await timeline.delete(id: message.id, authorID: user.id) }
                        } else if model.canModerateMessages(in: channel) {
                            Task { await timeline.moderateDelete(id: message.id) }
                        }
                    }
                    actions.canModerate = { [weak model] message in
                        message.author.id != model?.currentUser?.id && model?.canModerateMessages(in: channelID) == true
                    }
                    actions.talksWithShift = { [weak model] in model?.voice.talksWithShift == true }
                    actions.canPin = { [weak model] _ in model?.canModerateMessages(in: channelID) == true }
                    actions.pin = { [weak model] message, pinned in
                        guard let model, model.selectedChannelID == channelID, message.channelID == channelID else { return }
                        Task { await model.setPinned(message, pinned: pinned) }
                    }
                    actions.forward = { [weak model, target = $forwarding] message in
                        guard let model, model.selectedChannelID == channelID, message.channelID == channelID, message.delivery == .sent else { return }
                        target.wrappedValue = message
                    }
                    actions.canMarkUnread = { [weak model] message in model?.canMarkUnread(message) == true }
                    actions.markUnread = { [weak model] message in Task { await model?.markUnread(message) } }
                    actions.canPublish = { [weak model] _ in
                        model?.selectedChannel?.kind == .announcement && model?.canModerateMessages(in: channelID) == true
                    }
                    actions.publish = { [weak model] message in
                        guard let model, model.selectedChannelID == channelID, message.channelID == channelID, message.delivery == .sent else { return }
                        Task { await model.crosspostMessage(message) }
                    }
                    actions.report = { [weak model] message in
                        guard let model, model.selectedChannelID == channelID, message.channelID == channelID,
                              message.delivery == .sent, message.author.id != model.currentUser?.id else { return }
                        let guild: Snowflake? = if case .guild(let id) = model.scope { id } else { nil }
                        let preview = message.content.isEmpty ? message.author.displayName : message.content
                        model.menuRequest = .report(.message(channel: channelID, message: message.id, guild: guild),
                                                     preview: preview)
                    }
                    actions.gifFavorites = model.gifFavorites
                    actions.loadProfile = { [weak model] id in await model?.loadProfile(user: id) }
                    actions.openLink = { [weak model] link in Task { await model?.open(link: link) } }
                    actions.openMessage = { [weak timeline = timeline] id in Task { await timeline?.open(target: id) } }
                    actions.threadCard = { [weak model] message in model?.threadCard(for: message) }
                    actions.openThread = { [weak model] id in Task { await model?.openThreadCard(id) } }
                    actions.invitePreview = { [weak model] code in await model?.invitePreviewCached(code) }
                    actions.joinInvite = { [weak model] code in await model?.joinInvite(code) != nil }
                    actions.isGuildMember = { [weak model] guild in model?.guild(guild) != nil }
                    actions.liveAuthor = { [weak model] id in model?.liveAuthor(id) }
                    actions.loadBadges = { [weak model] id in await model?.loadUserBadges(id) ?? [] }
                    actions.tagSource = model
                    actions.profileExtras = { [weak model] id in
                        guard let model else { return ProfileCardLoaders(frame: { _ in nil }, games: { _ in [:] }) }
                        return ProfileCardLoaders(model, user: id)
                    }
                    actions.loadProfileEffect = { [weak model] sku in await model?.loadProfileEffect(sku) }
                    actions.note = { [weak model] id in model?.note(for: id) }
                    actions.saveNote = { [weak model] id, text in await model?.setUserNote(id, note: text) ?? false }
                    actions.messageUser = { [weak model] id, text in await model?.sendDirectMessage(to: id, text: text) ?? false }
                    actions.userMenu = { [weak model] user in
                        guard let model else { return AnyView(EmptyView()) }
                        return AnyView(UserMenuItems(model: model, user: user))
                    }
                }
            } else {
                ContentUnavailableView(LocalizedString.string("chat.timeline.noChannelTitle"), systemImage: "bubble.left.and.bubble.right", description: Text(LocalizedString.string("chat.timeline.noChannelDetail")))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(item: $creatingThread) { message in ThreadCreationView(message: message) }
        .onChange(of: editState.message?.id) { previous, current in
            if previous != nil, current == nil { actions.finishKeyboardAction(.edit) }
        }
        .sheet(item: $reactingTo, onDismiss: { actions.finishKeyboardAction(.reactions) }) { message in
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(LocalizedString.string(superReacting ? "chat.row.superReact" : "chat.row.react")).font(.headline)
                    Spacer()
                    if actions.reactBurst != nil {
                        Toggle(LocalizedString.string("chat.row.superReact"), systemImage: "sparkles", isOn: $superReacting)
                            .toggleStyle(.button)
                            .help(LocalizedString.string("chat.row.superReactHelp"))
                    }
                    Button(LocalizedString.string("chat.common.cancel")) { reactingTo = nil }
                        .keyboardShortcut(.cancelAction)
                }.padding([.top, .horizontal], 12)
                EmojiPickerView(guild: message.guildID ?? model.guild(owningChannel: message.channelID),
                                onEmoji: { choose in react(message, emoji: choose.name, custom: choose) },
                                onUnicodeEmoji: { emoji in react(message, emoji: emoji) })
            }
        }
        .onChange(of: model.selectedChannelID) { reactingTo = nil }
        .onChange(of: reactingTo == nil) { _, closed in if closed { superReacting = false } }
        .sheet(item: $forwarding) { message in ForwardPickerView(message: message) }
        .onChange(of: model.currentUser?.id) { _, user in
            reactingTo = nil
            if user == nil { creatingThread = nil; forwarding = nil }
        }
    }

    private func react(_ message: Message, emoji: String, custom: CustomEmoji? = nil) {
        reactingTo = nil
        guard model.selectedChannelID == message.channelID else { return }
        let reaction = Reaction(emoji: emoji, count: 0, me: false, custom: custom)
        if superReacting { actions.reactBurst?(message, reaction) } else { actions.react?(message, reaction) }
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
        var colors: [Snowflake: UInt32] = [:]
        var names: [Snowflake: String] = [:]
        if case .guild(let guild) = model.scope {
            (colors, names) = model.memberRenderMaps(guild: guild)
        } else {
            for member in model.currentMembers {
                if let color = member.colorRole?.color { colors[member.id] = color }
                if let nick = member.nickname { names[member.id] = nick }
            }
        }
        var display = MessageDisplayPreferences(model.userSettings)
        display.pluginRevision = PluginHost.shared.displayRevision
        var context = RowContext(density: model.appearance.density, accent: model.appearance.accent, meID: model.currentUser?.id, roleColors: colors, displayNames: names,
                                 display: display, developerMode: model.developerMode, scope: model.scope,
                                 type: Typography.shared.style, textColors: ThemeTextColors(themePalette))
        // JS display transforms land off-main after a row was drawn; reading the landed
        // set here makes the list reload (and re-measure) just those rows.
        context.pluginDisplayLandings = PluginHost.shared.landedDisplayMessageIDs
        _ = PluginHost.shared.displayLandingRevision
        return context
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
                if model.selectedPrivateChannel?.recipients.count == 1 {
                    Button(LocalizedString.string("chat.request.block"), role: .destructive) { block() }
                }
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

/// Stands where the composer does while the account cannot write in the channel.
struct ComposerLockBar: View {
    let lock: ComposerLock

    var body: some View {
        Label(lock.message, systemImage: "lock.fill")
            .font(.system(size: 13.5))
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: LayoutMetrics.bottomBarHeight, alignment: .leading)
            .composerGlass(in: Capsule())
    }
}

/// Floating Liquid Glass composer. The field and the send button are sibling glass shapes
/// in one GlassEffectContainer so the send button morphs out of the capsule.
struct Composer: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var channelID: Snowflake
    var placeholder: String
    var replyState: ReplyComposerState
    var editState: EditComposerState
    @State private var draft = ""
    @State private var input = ComposerInput()
    @State private var field = ComposerFieldMemory()
    @State private var attachmentDraft = AttachmentDraftStore()
    @State private var isDropTarget = false
    @State private var picker: NSOpenPanel?
    @State private var pickerToken = UUID()
    @State private var pasteError: String?
    @State private var stagingTask: Task<Void, Never>?
    @State private var isEnqueuing = false
    @State private var creatingPoll = false
    @State private var showsEmojiPicker = false
    @State private var showsFavoriteGIFs = false
    @State private var autocomplete = ComposerAutocompleteModel()
    @State private var slash = SlashCommandModel()
    /// The form a command with required options opened, or nil when no form is showing.
    @State private var slashForm: SlashCommandForm?
    @State private var loadingCommands = false
    @State private var showsTimestampPicker = false
    /// Why the last local slash command could not run, shown above the composer.
    @State private var localCommandError: String?
    /// The search a `/gif` or `/sticker` command opens its picker with.
    @State private var gifQuery = ""
    @State private var stickerQuery = ""
    @State private var opensStickers = false
    /// Server emoji for `:name:` autocomplete. The picker popover owns its own instance.
    @State private var emojiAutocomplete = EmojiPickerModel()
    @State private var voiceRecorder = VoiceMessageRecorder()
    @FocusState private var focused: Bool
    @State private var drop = SendDrop()

    private func moveDrop(shown: Bool, animated: Bool) {
        guard animated, !reduceMotion else { drop = SendDrop(shown: shown); return }
        let now = Date()
        drop.retarget(shown: shown, at: now)
        let token = drop.start
        DispatchQueue.main.asyncAfter(deadline: .now() + drop.duration + 0.02) {
            if drop.start == token { drop.settle() }
        }
    }

    private func sendDrop(_ shape: SendDrop.Shape) -> some View {
        let accent = model.appearance.accent
        let tint: Color? = accent == .monochrome ? nil : accent.color
        let foreground: Color = accent == .monochrome ? .primary : accent.contrastingForeground
        return Button(action: send) {
            Image(systemName: editState.message == nil ? "arrow.up" : "checkmark")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(foreground)
                .opacity(shape.content)
                .scaleEffect(0.6 + 0.4 * shape.content)
                .frame(width: shape.width, height: shape.height)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .composerGlass(in: Capsule(), tint: tint, rim: shape.content)
        .frame(width: SendDrop.diameter, height: SendDrop.diameter)
        .allowsHitTesting(shape.content > 0.9)
        .disabled(!canSend)
        .help(LocalizedString.string(editState.message == nil ? "chat.composer.sendHelp" : "chat.common.save"))
        .accessibilityLabel(LocalizedString.string(editState.message == nil ? "chat.composer.sendLabel" : "chat.common.save"))
        .accessibilityHint(editState.message == nil ? LocalizedString.string("chat.composer.sendHint") : "")
    }

    private func excerpt(_ text: String) -> String {
        SpoilerParser.preview(mentionText(text).shown, mayBeTruncated: true).replacingOccurrences(of: "\n", with: " ")
    }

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
            if let message = editState.message {
                ComposerNote(icon: "pencil", title: LocalizedString.string("chat.composer.editing"), excerpt: excerpt(message.content),
                             cancelLabel: LocalizedString.string("chat.common.cancel"), open: { editState.reveal() }, cancel: { editState.cancel() })
            } else if let reply = replyState.reply {
                ComposerNote(icon: "arrowshape.turn.up.left", title: LocalizedString.string("chat.composer.replyingTo", reply.author.displayName),
                             excerpt: reply.excerpt.isEmpty && reply.hasMedia ? LocalizedString.string("chat.composer.attachmentPreview") : excerpt(reply.excerpt),
                             cancelLabel: LocalizedString.string("chat.composer.cancelReply"), cancel: { replyState.cancel() })
            }
            if let notice = model.interactionNotice, notice.channel == channelID { noticeBanner(notice).transition(.opacity.combined(with: .move(edge: .bottom))) }
            slowmodeHint
            if editState.message == nil, SilentSend.isSilent(draft) {
                HStack(spacing: 6) {
                    Label(LocalizedString.string("composer.silent.notice"), systemImage: "bell.slash")
                        .font(.caption).foregroundStyle(.secondary)
                    Button(LocalizedString.string("composer.silent.remove")) { toggleSilent() }
                        .buttonStyle(.link).font(.caption)
                }
                .padding(.horizontal, 14)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            if let localCommandError {
                Label(localCommandError, systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14)
                    .accessibilityLabel(localCommandError)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        // One glass container: the send button is a water drop that pinches off the capsule
        // and coalesces back into it (see `SendDrop`). Driven per display frame only while it
        // moves; at rest the timeline is paused.
        if editState.message == nil && !voiceRecorder.isIdle {
            let accent = model.appearance.accent
            let accentColor: Color = accent == .monochrome ? .primary : accent.color
            let accentForeground: Color = accent == .monochrome ? Color(nsColor: .windowBackgroundColor) : accent.contrastingForeground
            VoiceMessageComposerBar(
                recorder: voiceRecorder,
                accent: accentColor,
                accentForeground: accentForeground,
                canSend: canSendVoiceMessage,
                onSend: sendVoiceMessage
            )
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        } else {
        TimelineView(.animation(paused: drop.start == nil)) { timeline in
        let shape = drop.shape(at: timeline.date)
        GlassEffectContainer(spacing: SendDrop.mergeDistance) {
        HStack(alignment: .bottom, spacing: 0) {
            HStack(alignment: .bottom, spacing: 10) {
                insertionTools
                TextField(placeholder, text: activeDraft, selection: activeSelection, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Typography.shared.style.text(size: 14.5))
                    .lineLimit(1...6)
                    .focused($focused)
                    .background(mentionHighlight.padding(.horizontal, -ComposerMentionHighlight.overhang))
                    .background(ComposerPasteMonitor(isActive: focused && acceptsAttachments) { paste($0) })
                    .background(ComposerTextWidth())
                    // Never disabled while sending: a disabled field resigns first responder and
                    // the next message would need a click. `canSend` already blocks a double send.
                    .padding(.vertical, 6)
                    .frame(minHeight: LayoutMetrics.control)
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
                            input.insertNewline(compose: &composerDraft, edit: &editState.draft,
                                                editing: editState.message != nil, context: inputContext)
                        case .submit:
                            // A visible suggestion owns Return, so Enter never sends a half-typed mention.
                            if slash.isVisible { acceptSlashCommand() }
                            else if autocomplete.isVisible { acceptSuggestion() }
                            else { send() }
                        }
                        return .handled
                    }
                    .onKeyPress(.upArrow, phases: .down) { press in
                        if slash.isVisible { slash.move(-1); return .handled }
                        if autocomplete.isVisible { autocomplete.move(-1); return .handled }
                        guard press.modifiers.intersection([.command, .option, .shift, .control]).isEmpty,
                              (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true,
                              draft.isEmpty, replyState.reply == nil, !attachmentDraft.isLoading,
                              attachmentDraft.attachments.isEmpty, !isEnqueuing,
                              let timeline = model.selectedTimeline, timeline.contextTarget == nil,
                              let author = model.currentUser?.id else { return .ignored }
                        return editState.selectLatest(in: timeline.messages, author: author, channel: channelID) ? .handled : .ignored
                    }
                    .onKeyPress(.downArrow) {
                        if slash.isVisible { slash.move(1); return .handled }
                        guard autocomplete.isVisible else { return .ignored }
                        autocomplete.move(1)
                        return .handled
                    }
                    // ⌫ arrives as the character it types, which is not the one `.delete` stands for.
                    .onKeyPress(keys: [.delete, "\u{7F}", .deleteForward], phases: [.down, .repeat]) { press in
                        guard press.modifiers.isDisjoint(with: [.command, .control]) else { return .ignored }
                        return deleteName(forward: press.key == .deleteForward) ? .handled : .ignored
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
                    .onChange(of: input.selectedOffsets(in: activeText, context: inputContext), initial: true) { field.selection = $1 }
                    .onSubmit(send)
                expressionTools
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minHeight: LayoutMetrics.bottomBarHeight)
            // Interactive glass lenses what scrolls underneath and stretches at the edges.
            .composerGlass(in: RoundedRectangle(cornerRadius: LayoutMetrics.bottomBarHeight / 2))
            Color.clear.frame(width: shape.slot, height: 1)
        }
        .overlay(alignment: .bottomTrailing) {
            if shape.diameter > 0.5 { sendDrop(shape) }
        }
        }
        }
        .onChange(of: canSend, initial: true) { old, new in moveDrop(shown: new, animated: old != new) }
        }
        }
        // Suggestions float above the composer instead of growing it, so the message list's
        // height (and its scroll position) stays put while the list opens and narrows.
        .overlay(alignment: .topLeading) {
            Group {
                if slash.isVisible { slashCommandList }
                else if autocomplete.isVisible { suggestionList }
            }
            .alignmentGuide(.top) { $0[.bottom] + 6 }
        }
        .overlay {
            if isDropTarget && acceptsAttachments {
                RoundedRectangle(cornerRadius: 16).strokeBorder(model.appearance.accent.color, lineWidth: 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard acceptsAttachments, !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
            stage(urls)
            return true
        } isTargeted: { isDropTarget = $0 }
        .sheet(isPresented: $creatingPoll) {
            PollComposerView { draft in
                guard model.selectedChannelID == channelID, let polls = model.service as? any PollClientService else { throw DiscordServiceError.unknownChannel }
                try await polls.createPoll(channel: channelID, draft: draft)
                guard model.selectedChannelID == channelID else { return }
                await model.timeline(for: channelID).refreshLatest()
            }
        }
        .sheet(isPresented: $showsTimestampPicker) {
            TimestampPickerView(onInsert: { token in
                showsTimestampPicker = false
                input.insert(token, compose: &composerDraft, edit: &editState.draft,
                             editing: editState.message != nil, context: inputContext)
                focused = true
            }, onCancel: { showsTimestampPicker = false })
        }
        .onChange(of: model.composerFormat) { _, request in
            // The menu bar sends the style to every composer; only the focused one applies it.
            guard let request, focused else { return }
            model.composerFormat = nil
            applyFormat(request.style)
        }
        .sheet(item: $slashForm) { form in
            SlashCommandFormView(form: form, submit: { values in
                let original = draft
                let body = await model.invokeApplicationCommand(form.command, guild: model.selectedChannel?.guildID,
                                                                channel: channelID, options: values)
                guard body != nil else { return model.commandError ?? LocalizedString.string("chat.composer.commandFailed") }
                input.reset()
                clearSpentDraft(original)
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
        .onChange(of: editState.generation) {
            stagingTask?.cancel()
            voiceRecorder.stopForInterruption()
            input.reset()
            field.names = [:]
            if editState.message != nil {
                showsFavoriteGIFs = false
                focused = true
            }
        }
        .onChange(of: model.selectedTimeline?.contextTarget != nil) { _, viewingContext in
            if viewingContext {
                voiceRecorder.stopForInterruption()
            }
        }
        .onChange(of: replyState.generation) { if replyState.reply != nil { focused = true } }
        .onChange(of: model.draftRevision) {
            draft = model.draft(for: channelID)
            focused = true
        }
        .onChange(of: draft) { _, value in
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
        .onDisappear { voiceRecorder.cancel(); discardAttachmentDraft(); model.flushDrafts() }
        .onChange(of: model.currentUser?.id) { showsFavoriteGIFs = false; voiceRecorder.cancel() }
        .onChange(of: channelID) {
            creatingPoll = false
            showsFavoriteGIFs = false
            voiceRecorder.cancel()
            discardAttachmentDraft()
            attachmentDraft.selectChannel(String(channelID))
            input.reset()
            draft = model.draft(for: channelID)
            focused = true
        }
        .paneMotion(value: accessorySignature, duration: 0.18)
    }

    /// Which accessory rows (reply, edit, attachments, notices) are showing, so they
    /// slide in and stack/unstack smoothly instead of pushing the composer pill down.
    private var accessorySignature: String {
        "\(editState.message != nil)|\(replyState.reply?.messageID ?? 0)|\(model.interactionNotice?.channel == channelID)|\(model.slowmodeSeconds(for: channelID) > 0)|\(editState.message == nil && SilentSend.isSilent(draft))|\(localCommandError ?? "")|\(attachmentDraft.attachments.count)|\(attachmentDraft.isLoading)|\(attachmentDraft.failure != nil)|\(voiceRecorder.state != .idle)"
    }

    private var insertionTools: some View {
        HStack(spacing: 2) {
            Button(action: chooseAttachments) { Image(systemName: "paperclip") }
                .buttonStyle(ComposerToolStyle())
                .disabled(editState.message != nil || attachmentDraft.isLoading || isEnqueuing)
                .help(LocalizedString.string("chat.composer.attachHelp"))
                .accessibilityLabel(LocalizedString.string("chat.composer.attachLabel"))
                .accessibilityHint(LocalizedString.string("chat.composer.attachHint"))
            if model.service is any PollClientService, editState.message == nil {
                Button { creatingPoll = true } label: { Image(systemName: "chart.bar.xaxis") }
                    .buttonStyle(ComposerToolStyle(isActive: creatingPoll))
                    .help(LocalizedString.string("chat.composer.createPoll"))
                    .accessibilityLabel(LocalizedString.string("chat.composer.createPoll"))
            }
            Menu {
                Button(LocalizedString.string("composer.insert.timestamp"), systemImage: "clock") { showsTimestampPicker = true }
                Menu(LocalizedString.string("composer.format.menu"), systemImage: "textformat") { formatButtons }
                if editState.message == nil {
                    Divider()
                    Button(LocalizedString.string("composer.silent.menu"),
                           systemImage: SilentSend.isSilent(draft) ? "checkmark" : "bell.slash") { toggleSilent() }
                }
            } label: { Image(systemName: "plus") }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(ComposerToolStyle(isActive: showsTimestampPicker))
                .fixedSize()
                .help(LocalizedString.string("composer.insert.menu"))
                .accessibilityLabel(LocalizedString.string("composer.insert.menu"))
        }
    }

    private var expressionTools: some View {
        HStack(spacing: 2) {
            if editState.message == nil {
                Button { voiceRecorder.start() } label: { Image(systemName: "mic") }
                    .buttonStyle(ComposerToolStyle())
                    .disabled(isEnqueuing || !voiceRecorder.isIdle || model.slowmodeRemaining(for: channelID) > 0)
                    .help(LocalizedString.string("chat.composer.recordVoice"))
                    .accessibilityLabel(LocalizedString.string("chat.composer.recordVoice"))
                    .accessibilityHint(LocalizedString.string("chat.composer.recordVoiceHint"))
            }
            if editState.message == nil { giftButton }
            favoriteGIFButton
            Button { showsEmojiPicker.toggle() } label: { Image(systemName: "face.smiling") }
                .buttonStyle(ComposerToolStyle(isActive: showsEmojiPicker))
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
                                    canConvertLinks: EmojiLinkConversion.convert(activeText) != nil,
                                    initialQuery: stickerQuery, startsOnStickers: opensStickers)
                }
                .onChange(of: showsEmojiPicker) { _, shown in if !shown { stickerQuery = ""; opensStickers = false } }
        }
    }

    /// Gifting happens on discord.com only; the app has no purchase form or endpoint.
    private var giftButton: some View {
        let title = LocalizedString.string("chat.composer.gift")
        return Button {
            ExternalURLRouter.shared.openNitro(label: title)
        } label: { Image(systemName: "gift") }
            .buttonStyle(ComposerToolStyle())
            .help(title)
            .accessibilityLabel(title)
    }

    @ViewBuilder private var favoriteGIFButton: some View {
        if let account = model.currentUser?.id, editState.message == nil {
            let title = LocalizedString.string("chat.favoriteGIF.pickerTitle")
            Button { showsFavoriteGIFs.toggle() } label: {
                Text("GIF")
                    .font(.system(size: 9, weight: .semibold))
                    .padding(.horizontal, 3)
                    .frame(height: 15)
                    .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(lineWidth: 1) }
            }
            .buttonStyle(ComposerToolStyle(isActive: showsFavoriteGIFs))
            .help(title)
            .accessibilityLabel(title)
            .onChange(of: showsFavoriteGIFs) { _, shown in if !shown { gifQuery = "" } }
            .popover(isPresented: $showsFavoriteGIFs, arrowEdge: .bottom) {
                FavoriteGIFPicker(account: account, store: model.gifFavorites, canSend: canSendFavoriteGIF,
                                  playsGIFs: model.userSettings?.gifAutoPlay != false, initialQuery: gifQuery,
                                  search: model.service.searchGIFs(query:)) {
                    sendFavoriteGIF($0, account: account)
                }
                .id(account)
            }
        }
    }

    private var canSendVoiceMessage: Bool {
        editState.message == nil && !isEnqueuing && model.slowmodeRemaining(for: channelID) == 0
    }

    private func sendVoiceMessage(_ recording: VoiceMessageRecording) {
        guard canSendVoiceMessage, model.selectedChannelID == channelID, let author = model.currentUser else { return }
        let timeline = model.timeline(for: channelID)
        let upload = MessageUpload(
            filename: "voice-message.ogg",
            data: recording.oggData,
            durationSecs: recording.durationSecs,
            waveform: recording.waveformBase64
        )
        let owner = pickerToken
        let token = replyState.generation
        let replyID = replyState.reply?.messageID
        isEnqueuing = true
        Task {
            guard pickerToken == owner, model.selectedChannelID == channelID,
                  model.currentUser?.id == author.id,
                  model.slowmodeRemaining(for: channelID) == 0,
                  editState.message == nil else {
                if pickerToken == owner { isEnqueuing = false }
                return
            }
            let success = await timeline.send("", author: author, replyTo: replyID, files: [upload], ttsAllowed: false, onEnqueued: {
                guard pickerToken == owner, model.selectedChannelID == channelID else { return }
                isEnqueuing = false
            })
            if pickerToken == owner { isEnqueuing = false }
            if success, model.currentUser?.id == author.id {
                model.recordPulseOutgoing(channel: channelID)
                replyState.complete(generation: token, channelID: channelID)
                model.noteSent(to: channelID)
            }
        }
    }

    private var canSendFavoriteGIF: Bool {
        editState.message == nil && !isEnqueuing && !attachmentDraft.isLoading && model.slowmodeRemaining(for: channelID) == 0
    }

    private func sendFavoriteGIF(_ favorite: FavoriteGIF, account: Snowflake) {
        guard canSendFavoriteGIF, model.selectedChannelID == channelID, model.currentUser?.id == account else { return }
        let owner = pickerToken
        let replyGeneration = replyState.generation
        let replyID = replyState.reply?.messageID
        isEnqueuing = true
        Task {
            let sent = await model.sendFavoriteGIF(favorite, channel: channelID, account: account, replyTo: replyID) {
                guard pickerToken == owner, model.selectedChannelID == channelID, model.currentUser?.id == account else { return }
                showsFavoriteGIFs = false
                focused = true
            }
            if pickerToken == owner { isEnqueuing = false }
            if sent, model.currentUser?.id == account {
                replyState.complete(generation: replyGeneration, channelID: channelID)
            }
        }
    }

    @ViewBuilder private var attachmentBar: some View {
        if attachmentDraft.isLoading { ProgressView(LocalizedString.string("chat.composer.preparingAttachments")).controlSize(.small).padding(.horizontal, 14).transition(.opacity) }
        if !attachmentDraft.attachments.isEmpty {
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(attachmentDraft.attachments) { file in
                        StagedAttachmentView(file: file, remove: { attachmentDraft.remove(id: file.id) },
                                             setSpoiler: { attachmentDraft.setSpoiler($0, for: file.id) })
                    }
                }
            }
            .frame(height: CGFloat(min(attachmentDraft.attachments.count, 3) * 36 - 6))
            .scrollBounceBehavior(.basedOnSize)
            .transition(.opacity)
        }
        if let failure = attachmentDraft.failure {
            Text(pasteError ?? attachmentError(failure)).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14)
                .transition(.opacity)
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
        pasteError = nil
        pickerToken = UUID(); picker?.cancel(nil); picker = nil
        stagingTask?.cancel(); stagingTask = nil
        attachmentDraft.selectChannel(nil)
        isEnqueuing = false
    }
    private var acceptsAttachments: Bool {
        editState.message == nil && !isEnqueuing && !attachmentDraft.isLoading && picker == nil
            && model.selectedChannelID == channelID && model.selectedTimeline?.contextTarget == nil
            && attachmentDraft.channelID == String(channelID)
    }

    private func stage(_ urls: [URL]) {
        pasteError = nil
        let owner = pickerToken
        stagingTask?.cancel()
        stagingTask = Task {
            guard !Task.isCancelled, owner == pickerToken, acceptsAttachments else { return }
            await attachmentDraft.stage(urls)
        }
    }
    private func paste(_ content: ComposerPaste.Content) {
        switch content {
        case .files(let urls): stage(urls)
        case .image(let data, let fileExtension):
            let owner = pickerToken, context = inputContext
            pasteError = nil
            stagingTask?.cancel()
            stagingTask = Task {
                do {
                    let file = try await ComposerPaste.ImageWriter.shared.prepare(
                        data, fileExtension: fileExtension, limit: AttachmentDraftStore.maximumFileBytes)
                    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
                    guard !Task.isCancelled, owner == pickerToken, context == inputContext, acceptsAttachments else { return }
                    await attachmentDraft.stage([file])
                } catch {
                    guard !Task.isCancelled, owner == pickerToken, context == inputContext, acceptsAttachments else { return }
                    if let failure = error as? AttachmentDraftStore.Failure {
                        attachmentDraft.reportFailure(failure)
                    } else {
                        pasteError = error.localizedDescription
                        attachmentDraft.reportFailure(.unreadable)
                    }
                }
            }
        }
    }
    private func chooseAttachments() {
        guard acceptsAttachments else { return }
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
                stage(panel.urls)
            }
        }
    }

    private var inputContext: String {
        "\(channelID):\(editState.message?.id.description ?? "compose"):\(editState.generation)"
    }

    /// Commit user edits immediately. Restoring a draft on appearance or channel
    /// change must never count as a later edit from this window.
    private var composerDraft: String {
        get { draft }
        nonmutating set {
            // Inout also writes back when the edit targeted the other buffer.
            if newValue != draft { editDraft(newValue) }
        }
    }

    private func editDraft(_ value: String) {
        draft = value
        model.setDraft(value, for: channelID)
    }

    private func clearSpentDraft(_ original: String) {
        guard draft == original else { return }
        field.names = [:]
        draft = ""
        model.clearDraft(ifMatching: original, for: channelID)
    }

    private var activeText: String { editState.message == nil ? draft : editState.draft }

    /// The draft as the field shows it: with names instead of ids.
    private func mentionText(_ draft: String) -> ComposerMentionText {
        ComposerMentionText(draft) { field.ref($0, $1, in: model, orFrom: editState.message) }
    }

    /// ⌫ and ⌦ take a whole name. The field would take one letter first, and ⌘Z would then bring
    /// the name back letter by letter.
    private func deleteName(forward: Bool) -> Bool {
        let text = mentionText(activeText), caret = input.selectedOffsets(in: activeText, context: inputContext)
        guard caretOffset != nil, caret.isEmpty,
              (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true,
              let name = text.mentions.first(where: { (forward ? $0.draft.lowerBound : $0.draft.upperBound) == caret.lowerBound }) else { return false }
        field.names.merge(text.names) { $0.union($1) }
        return input.replace(name.draft, with: "", compose: &composerDraft, edit: &editState.draft,
                             editing: editState.message != nil, context: inputContext)
    }

    private var mentionHighlight: some View {
        let text = mentionText(activeText), accent = model.appearance.accent.color
        return ComposerMentionHighlight(text: text.shown, marks: text.mentions.map {
            .init(range: $0.shown, color: NSColor($0.ref.color.map { Color(rgb: $0) } ?? accent))
        }, focused: focused, memory: field)
    }

    private var activeDraft: Binding<String> {
        Binding(get: { mentionText(activeText).shown }, set: { value in
            let text = mentionText(activeText)
            guard !value.utf16.elementsEqual(text.shown.utf16) else { return }
            field.early = nil
            let reported = ComposerInput.offsets(of: field.reported, in: value)
            let edit = text.edited(to: value, replacing: field.selection, caret: reported?.upperBound,
                                   // A name from another channel only counts if it is one here as well.
                                   names: field.names.filter { name, ids in ids.allSatisfy { mentionText($0).shown == name } })
            field.names.merge(text.names) { $0.union($1) }
            if editState.message == nil { editDraft(edit.draft) } else { editState.draft = edit.draft }
            // The field shows its own edit already. Only a text that came out different, like one
            // where a whole name went, needs its caret put in place.
            let next = mentionText(edit.draft)
            let selection = next.shown.utf16.elementsEqual(value.utf16)
                ? reported.map { next.draftRange($0, from: nil, pointing: false) } : edit.caret..<edit.caret
            input.select(selection, in: edit.draft, context: inputContext)
            // The next edit can come before this one is drawn.
            field.selection = selection
        })
    }

    private var activeSelection: Binding<TextSelection?> {
        let context = inputContext
        return Binding(get: {
            let text = mentionText(activeText)
            if let early = field.early, early.draft == text.draft { return early.selection }
            return input.selection(in: activeText, context: context, shown: text.shown, map: text.shownRange)
        }, set: {
            // Ignore selection writes from a previous channel or edit session.
            guard inputContext == context else { return }
            let text = mentionText(activeText), offsets = ComposerInput.offsets(of: $0, in: text.shown)
            field.reported = $0
            field.early = offsets != nil && field.isAhead(of: text.shown) ? (text.draft, $0) : nil
            let pointing = [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(NSApp.currentEvent?.type)
            input.select(offsets.map { text.draftRange($0, from: field.selection, pointing: pointing) },
                         in: activeText, context: context)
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
                        .transition(.opacity)
                        .accessibilityLabel(LocalizedString.string("chat.composer.slowmodeLabel"))
                        .accessibilityValue(LocalizedString.string("chat.composer.slowmodeRemaining", remaining))
                }
            }
        }
    }

    private func send() {
        guard canSend else { return }
        if let message = editState.message {
            guard let user = model.currentUser, model.selectedChannelID == channelID,
                  message.channelID == channelID, message.isEditable(by: user.id) else { return }
            let text = editState.draft
            let generation = editState.generation
            editState.saving = true
            Task {
                // Link cleaning, then plugin hook: a plugin may rewrite the edit or cancel it.
                guard let text = await model.applyPluginEditHooks(text, channel: channelID) else {
                    if editState.generation == generation { editState.saving = false }
                    return
                }
                guard editState.generation == generation, editState.message?.id == message.id,
                      model.selectedChannelID == channelID, model.currentUser?.id == user.id else {
                    if editState.generation == generation { editState.saving = false }
                    return
                }
                let success = await model.timeline(for: channelID).edit(id: message.id, content: text, authorID: user.id)
                if editState.generation == generation {
                    editState.saving = false
                    if success { editState.cancel() }
                }
            }
            return
        }
        let typed = draft
        guard let text = outgoingText(for: typed) else { return }
        guard model.selectedChannelID == channelID, let author = model.currentUser else { return }
        let timeline = model.timeline(for: channelID)
        let files = attachmentDraft.attachments.map { MessageUpload(filename: $0.filename, data: $0.data) }
        let owner = pickerToken
        let fileIDs = attachmentDraft.attachments.map(\.id)
        isEnqueuing = true
        let token = replyState.generation
        let replyID = replyState.reply?.messageID
        Task {
            // Plugin hook: a plugin may rewrite the message, add attachments or cancel it.
            guard let outgoing = await model.applyPluginSendHooks(OutgoingMessage(content: text, attachments: files), channel: channelID) else {
                if pickerToken == owner { isEnqueuing = false }
                return
            }
            guard pickerToken == owner, model.selectedChannelID == channelID,
                  model.currentUser?.id == author.id,
                  model.slowmodeRemaining(for: channelID) == 0,
                  editState.message == nil else {
                if pickerToken == owner { isEnqueuing = false }
                return
            }
            let success = await timeline.send(outgoing.content, author: author, replyTo: replyID, files: outgoing.attachments,
                                              ttsAllowed: model.userSettings?.enableTtsCommand ?? true, onEnqueued: {
                guard pickerToken == owner, model.selectedChannelID == channelID else { return }
                isEnqueuing = false
                guard draft == typed, attachmentDraft.attachments.map(\.id) == fileIDs else { return }
                input.reset(); clearSpentDraft(typed); attachmentDraft.clear()
            })
            if pickerToken == owner { isEnqueuing = false }
            if success, model.currentUser?.id == author.id {
                model.recordPulseOutgoing(channel: channelID)
                replyState.complete(generation: token, channelID: channelID)
                model.noteSent(to: channelID)
            }
        }
    }

    /// The text to send for a draft. A local slash command expands here (`/shrug hi` becomes the
    /// message text) or runs its own action and returns nil, so the send path below only ever
    /// sees final message text. Plugins that rewrite outgoing text hook in at this function.
    private func outgoingText(for typed: String) -> String? {
        localCommandError = nil
        guard editState.message == nil else { return typed }
        guard let invocation = LocalSlashCommand.parse(typed) else { return LinkCleaner.cleanIfEnabled(typed) }
        switch LocalSlashCommand.action(for: invocation) {
        case .failure(let failure):
            localCommandError = failure.message
            return nil
        case .success(.send(let expanded)):
            return LinkCleaner.cleanIfEnabled(expanded)
        case .success(let action):
            runLocalSlash(action, typed: typed)
            return nil
        }
    }

    private func runLocalSlash(_ action: LocalSlashCommand.Action, typed: String) {
        let channel = channelID
        let owner = pickerToken
        isEnqueuing = true
        Task {
            defer { if pickerToken == owner { isEnqueuing = false } }
            let outcome = await model.performLocalSlash(action)
            let stillHere = model.selectedChannelID == channel
            switch outcome {
            case .done where stillHere:
                if draft == typed { input.reset(); clearSpentDraft(typed) }
            case .done:
                // `/msg` moved to another conversation; the command's own draft is spent.
                model.clearDraft(ifMatching: typed, for: channel)
            case .openGIFs(let query) where stillHere:
                gifQuery = query
                showsFavoriteGIFs = true
            case .openStickers(let query) where stillHere:
                stickerQuery = query
                opensStickers = true
                showsEmojiPicker = true
            case .failed(let message) where stillHere:
                localCommandError = message
            default:
                break
            }
        }
    }

    @ViewBuilder private var formatButtons: some View {
        ForEach(ComposerFormatStyle.allCases) { style in
            Button(LocalizedString.string(style.titleKey), systemImage: style.symbol) { applyFormat(style) }
        }
    }

    /// Adds or removes the `@silent` prefix (Discord's "send without a notification").
    private func toggleSilent() {
        let offsets = input.selectedOffsets(in: draft, context: inputContext)
        let result = SilentSend.toggled(draft, selection: offsets)
        guard result.text.count <= ComposerInput.limit else { return }
        editDraft(result.text)
        let range = String.Index(utf16Offset: result.selection.lowerBound, in: result.text)
            ..< String.Index(utf16Offset: result.selection.upperBound, in: result.text)
        input.select(TextSelection(range: range), in: result.text, context: inputContext)
        focused = true
    }

    /// Wraps the selection in the style's Discord markdown (or unwraps it) and keeps it selected.
    private func applyFormat(_ style: ComposerFormatStyle) {
        let text = activeText
        let offsets = input.selectedOffsets(in: text, context: inputContext)
        guard let result = ComposerFormatting.apply(style, to: text, selection: offsets) else { return }
        if editState.message != nil { editState.draft = result.text } else { editDraft(result.text) }
        let range = String.Index(utf16Offset: result.selection.lowerBound, in: result.text)
            ..< String.Index(utf16Offset: result.selection.upperBound, in: result.text)
        input.select(TextSelection(range: range), in: result.text, context: inputContext)
        focused = true
    }

    private func insertEmoji(_ emoji: CustomEmoji) {
        guard emoji.available || PluginHost.shared.allowsPicking(emoji) else { return }
        input.insert(emoji.token, compose: &composerDraft, edit: &editState.draft,
                     editing: editState.message != nil, context: inputContext)
        focused = true
    }

    private func insertUnicodeEmoji(_ character: String) {
        input.insert(character, compose: &composerDraft, edit: &editState.draft,
                     editing: editState.message != nil, context: inputContext)
        focused = true
    }

    /// The caret as a UTF-16 offset, or nil when the stored selection belongs to another buffer.
    private var caretOffset: Int? {
        input.caretOffset(in: activeText, context: inputContext)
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
        let local = LocalSlashCommand.catalog(model.availableLocalSlashCommands())
        let commands = model.applicationCommands(channel: channelID)
        slash.update(text: activeText, caret: caret, commands: local + commands)
        guard commands.isEmpty, !loadingCommands else { return }
        loadingCommands = true
        Task {
            await model.loadApplicationCommands(channel: channelID, guild: guild)
            loadingCommands = false
            guard model.selectedChannelID == channelID else { return }
            slash.update(text: activeText, caret: caretOffset ?? activeText.utf16.count,
                         commands: local + model.applicationCommands(channel: channelID))
        }
    }

    /// Inserts `/name ` and then either opens the form for its required options or sends it.
    private func acceptSlashCommand() {
        guard let accepted = slash.accept() else { return }
        input.replace(accepted.start..<accepted.end, with: accepted.insert,
                      compose: &composerDraft, edit: &editState.draft,
                      editing: editState.message != nil, context: inputContext)
        focused = true
        // A local command waits for its arguments: Return then runs it through `send()`.
        guard !LocalSlashCommand.isLocal(accepted.command.id) else { return }
        switch SlashCommandChoice.of(accepted.command) {
        case .form(let command): slashForm = SlashCommandForm(command: command)
        case .invoke(let command): Task { await runCommand(command, options: []) }
        }
    }

    /// Sends one command and clears the composer. The model keeps the part of the answer the
    /// gateway will not deliver.
    private func runCommand(_ command: ApplicationCommand, options: [CommandOptionValue]) async {
        let original = draft
        let body = await model.invokeApplicationCommand(command, guild: model.selectedChannel?.guildID,
                                                        channel: channelID, options: options)
        guard body != nil, model.selectedChannelID == channelID else { return }
        input.reset()
        clearSpentDraft(original)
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
                    .background(index == slash.selected ? model.appearance.accent.selectionFill : .clear)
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
                      compose: &composerDraft, edit: &editState.draft,
                      editing: editState.message != nil, context: inputContext)
        focused = true
    }

    private var suggestionList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(autocomplete.suggestions.enumerated()), id: \.element.id) { index, suggestion in
                Button {
                    autocomplete.select(index)
                    acceptSuggestion()
                } label: {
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
                    .background(index == autocomplete.selected ? model.appearance.accent.selectionFill : .clear)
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
        guard editState.message == nil, !isEnqueuing, model.selectedChannelID == channelID,
              model.slowmodeRemaining(for: channelID) == 0, let author = model.currentUser else { return }
        let timeline = model.timeline(for: channelID)
        let owner = pickerToken
        isEnqueuing = true
        Task {
            defer { if pickerToken == owner { isEnqueuing = false } }
            guard let outgoing = await model.applyPluginSendHooks(OutgoingMessage(content: "", stickerIDs: [sticker.id]),
                                                                  channel: channelID),
                  pickerToken == owner, model.selectedChannelID == channelID,
                  model.currentUser?.id == author.id,
                  editState.message == nil,
                  model.slowmodeRemaining(for: channelID) == 0 else { return }
            if !outgoing.content.isEmpty || !outgoing.attachments.isEmpty {
                if await timeline.send(outgoing.content, author: author, files: outgoing.attachments,
                                       ttsAllowed: model.userSettings?.enableTtsCommand ?? true),
                   model.currentUser?.id == author.id {
                    model.noteSent(to: channelID)
                }
            }
            if outgoing.stickerIDs.contains(sticker.id),
               model.currentUser?.id == author.id,
               model.slowmodeRemaining(for: channelID) == 0,
               await timeline.sendSticker(sticker, author: author),
               model.currentUser?.id == author.id {
                model.noteSent(to: channelID)
            }
        }
    }
}

private struct ComposerToolStyle: ButtonStyle {
    var isActive = false

    func makeBody(configuration: Configuration) -> some View {
        Tool(configuration: configuration, isActive: isActive)
    }

    private struct Tool: View {
        let configuration: Configuration
        let isActive: Bool
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var colorScheme
        @State private var isHovered = false

        private var isHighlighted: Bool { isEnabled && (isActive || isHovered || configuration.isPressed) }

        var body: some View {
            let ink = colorScheme == .dark ? Color.white : Color.black
            configuration.label
                .font(.system(size: 16, weight: .medium))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(ink.opacity(isEnabled ? (isHighlighted ? 1 : 0.72) : 0.38))
                .frame(width: LayoutMetrics.control, height: LayoutMetrics.control)
                .background {
                    RoundedRectangle(cornerRadius: LayoutMetrics.rowRadius)
                        .fill(Color.primary.opacity(isHighlighted ? (configuration.isPressed ? 0.15 : 0.08) : 0))
                }
                .contentShape(Rectangle())
                .onHover { isHovered = $0 }
        }
    }
}

struct TypingIndicator: View {
    var users: [User]
    /// Last non-empty list, so the text stays put while the indicator fades out.
    @State private var shown: [User] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        // Always laid out at the same size; only opacity animates.
        HStack(spacing: 6) {
            TypingDots(active: !users.isEmpty)
            Text(label).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
        }
        .onAppear { if !users.isEmpty { shown = users } }
        .onChange(of: users) { if !users.isEmpty { shown = users } }
        .padding(.leading, 9)
        .padding(.trailing, 11)
        .frame(height: LayoutMetrics.typingIndicatorHeight)
        // It floats over the messages when the list is scrolled up, so it needs its own ground.
        .background { if !users.isEmpty { Capsule().fill(.regularMaterial) } }
        .opacity(users.isEmpty ? 0 : 1)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: users.isEmpty)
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

/// Three pulsing dots. Core Animation runs the pulse, so a busy channel costs no redraws.
private struct TypingDots: NSViewRepresentable {
    var active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> DotsView { DotsView() }
    func updateNSView(_ view: DotsView, context: Context) { view.pulses = active && !reduceMotion }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DotsView, context: Context) -> CGSize? { DotsView.size }

    final class DotsView: NSView {
        static let size = CGSize(width: 18.5, height: 4.5)
        private let dots = (0..<3).map { _ in CALayer() }
        var pulses = false { didSet { if pulses != oldValue { updatePulse() } } }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            for (index, dot) in dots.enumerated() {
                dot.frame = CGRect(x: CGFloat(index) * 7, y: 0, width: 4.5, height: 4.5)
                dot.cornerRadius = 2.25
                dot.opacity = 0.7
                layer?.addSublayer(dot)
            }
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override var wantsUpdateLayer: Bool { true }

        override func updateLayer() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                for dot in dots { dot.backgroundColor = NSColor.secondaryLabelColor.cgColor }
            }
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Layers drop their animations when they leave a window.
            updatePulse()
        }

        private func updatePulse() {
            for (index, dot) in dots.enumerated() {
                dot.removeAnimation(forKey: "pulse")
                guard pulses, window != nil else { continue }
                let pulse = CAKeyframeAnimation(keyPath: "opacity")
                pulse.values = [0.35, 1, 0.35, 0.35]
                pulse.keyTimes = [0, 0.25, 0.5, 1]
                pulse.duration = 1.25
                pulse.timeOffset = 1.25 - Double(index) * 0.18
                pulse.repeatCount = .infinity
                pulse.isRemovedOnCompletion = false
                dot.add(pulse, forKey: "pulse")
            }
        }
    }
}

/// Channel actions (topic, call, group, follow, activities) behind a visible toolbar menu.
/// The window title and subtitle carry the channel name and topic.
struct ChannelActionsMenu: View {
    var canShowThreads = false
    var onShowThreads: (() -> Void)?
    var onShowNotifications: (() -> Void)?
    @Environment(AppModel.self) private var model
    @State private var showsTopic = false
    @State private var showsParticipants = false
    @State private var renamingGroup = false
    @State private var groupName = ""
    @State private var confirmingLeave = false
    @State private var following: Channel?
    @State private var showingActivities = false
    @State private var managingRecipients: GroupDMRecipientsTarget?
    @State private var importingGroupIcon = false
    @State private var groupIconTarget: (channel: Snowflake, account: Snowflake)?
    @State private var updatingGroupIcon = false
    @State private var groupIconError: String?

    /// False when the menu would be empty (Friends, a voice channel without a topic).
    private var hasActions: Bool {
        if model.selectedPrivateChannel != nil || topic != nil { return true }
        return model.selectedChannel?.kind.isMessageable == true
    }

    var body: some View {
        Menu {
            if let onShowThreads, canShowThreads {
                Button(LocalizedString.string("chat.threads.title"), systemImage: "number.square", action: onShowThreads)
            }
            if let onShowNotifications, model.selectedChannel != nil {
                Button(LocalizedString.string("root.notifications"), systemImage: "bell", action: onShowNotifications)
            }
            if (onShowThreads != nil && canShowThreads) || (onShowNotifications != nil && model.selectedChannel != nil) {
                Divider()
            }
            if model.selectedChannel?.threadKind != nil {
                Button(LocalizedString.string("chat.threads.participants"), systemImage: "person.2") { showsParticipants = true }
                Divider()
            }
            if topic != nil {
                Button(LocalizedString.string("chat.header.showTopic"), systemImage: "text.alignleft") { showsTopic = true }
                Divider()
            }
            if let dm = model.selectedPrivateChannel {
                if model.isRinging(dm.id) {
                    Button(LocalizedString.string("chat.header.stopRinging"), systemImage: "phone.down") {
                        Task { await model.stopRinging(dm.id) }
                    }
                } else {
                    Button(LocalizedString.string("chat.header.startCall"), systemImage: "phone") {
                        model.startPrivateCall(dm)
                    }
                }
            }
            if let dm = model.selectedPrivateChannel, dm.isGroup {
                Button(LocalizedString.string("chat.header.renameGroup"), systemImage: "pencil") {
                    groupName = dm.name ?? ""
                    renamingGroup = true
                }
                Button(LocalizedString.string("chat.header.changeGroupIcon"), systemImage: "photo") {
                    guard let account = model.currentUser?.id else { return }
                    groupIconTarget = (channel: dm.id, account: account)
                    importingGroupIcon = true
                }
                .disabled(updatingGroupIcon)
                if dm.iconURL != nil {
                    Button(LocalizedString.string("chat.header.removeGroupIcon"), systemImage: "minus.circle", role: .destructive) {
                        guard let account = model.currentUser?.id else { return }
                        updateGroupIcon(channel: dm.id, account: account, file: nil)
                    }
                    .disabled(updatingGroupIcon)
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
        } label: {
            Label(LocalizedString.string("chat.header.actions"), systemImage: "ellipsis.circle")
        }
        // Without the chevron the menu sizes its glyph like the toolbar buttons beside it.
        .menuIndicator(.hidden)
        .disabled(!hasActions)
        .help(LocalizedString.string("chat.header.actions"))
        .sheet(item: $following) { channel in FollowAnnouncementView(channel: channel) }
        .sheet(item: $managingRecipients) { target in GroupDMRecipientsView(channel: target.id) }
        .fileImporter(isPresented: $importingGroupIcon, allowedContentTypes: [.png, .jpeg, .gif], allowsMultipleSelection: false) { result in
            guard let target = groupIconTarget else { return }
            groupIconTarget = nil
            guard model.currentUser?.id == target.account else { return }
            if case .success(let urls) = result, let url = urls.first {
                updateGroupIcon(channel: target.channel, account: target.account, file: url)
            } else {
                groupIconError = AvatarUpload.Failure.unreadable.message
            }
        } onCancellation: {
            groupIconTarget = nil
        }
        .alert(LocalizedString.string("chat.header.groupIconFailed"), isPresented: Binding(
            get: { groupIconError != nil }, set: { if !$0 { groupIconError = nil } }
        )) {
            Button(LocalizedString.string("common.dismiss"), role: .cancel) {}
        } message: {
            Text(groupIconError ?? "")
        }
        .sheet(isPresented: $showingActivities) {
            if let channel = model.selectedChannel { ActivitiesView(channel: channel.id).id(channel.id) }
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
        .popover(isPresented: $showsParticipants, arrowEdge: .bottom) {
            if let thread = model.selectedChannel, thread.threadKind != nil {
                ThreadParticipantsView(thread: thread.id).id(thread.id)
            }
        }
        .popover(isPresented: $showsTopic, arrowEdge: .bottom) {
            if let topic {
                Text(topic).font(.callout).textSelection(.enabled).padding(14).frame(maxWidth: 360, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func saveGroupName() {
        let value = groupName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, let dm = model.selectedPrivateChannel, dm.isGroup else { return }
        renamingGroup = false
        Task { _ = await model.editGroupDM(dm.id, name: value) }
    }

    private func updateGroupIcon(channel: Snowflake, account: Snowflake, file: URL?) {
        guard !updatingGroupIcon, model.currentUser?.id == account else { return }
        updatingGroupIcon = true
        Task {
            defer { updatingGroupIcon = false }
            do {
                let icon: String?
                if let file {
                    icon = try await Task.detached { try AvatarUpload.groupIconDataURI(for: file) }.value
                } else {
                    icon = nil
                }
                guard model.currentUser?.id == account else { return }
                await model.editGroupDM(channel, icon: icon, clearIcon: file == nil)
            } catch {
                guard model.currentUser?.id == account else { return }
                groupIconError = (error as? AvatarUpload.Failure)?.message ?? AvatarUpload.Failure.unreadable.message
            }
        }
    }

    private var topic: String? {
        model.selectedChannel?.topic.flatMap { $0.isEmpty ? nil : $0 }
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
    /// Replies go to the live channel. Keep the original reference while
    /// fetching its latest page, and leave the existing draft alone on failure.
    @discardableResult
    func prepare(_ message: Message, in timeline: ChannelTimeline) -> Task<Void, Never>? {
        let channel = timeline.channelID
        guard channelID == channel, message.channelID == channel, message.delivery == .sent else { return nil }
        guard timeline.contextTarget != nil else {
            select(message, channelID: channel)
            return nil
        }
        generation += 1
        let request = generation
        return Task { [weak self] in
            guard let self, generation == request, channelID == channel else { return }
            await timeline.returnToLatest()
            guard generation == request, channelID == channel, timeline.contextTarget == nil else { return }
            select(message, channelID: channel)
        }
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
    /// Counts how often the message was to be brought into view.
    private(set) var reveals = 0
    func reveal() { reveals += 1 }
    func switchChannel(_ channelID: Snowflake) {
        guard self.channelID != channelID else { return }
        self.channelID = channelID
        cancel()
    }
    func canUseComposer(in timeline: ChannelTimeline) -> Bool {
        guard timeline.contextTarget != nil else { return true }
        guard let message, message.channelID == timeline.channelID else { return false }
        return timeline.messages.contains { $0.id == message.id && $0.delivery == .sent }
    }

    func selectLatest(in messages: [Message], author: Snowflake, channel: Snowflake) -> Bool {
        guard message == nil, !saving, channelID == channel,
              let latest = messages.last(where: { $0.channelID == channel && !$0.content.isEmpty && $0.isEditable(by: author) }) else { return false }
        select(latest, channelID: channel)
        return true
    }
    func select(_ message: Message, channelID: Snowflake) {
        guard self.channelID == channelID, message.channelID == channelID, message.delivery == .sent else { return }
        self.message = message
        draft = message.content
        saving = false
        generation += 1
        reveal()
    }
    func cancel() { message = nil; draft = ""; saving = false; generation += 1 }
}

/// What the composer is about to do with a message: edit it, or reply to it.
struct ComposerNote: View {
    var icon: String
    var title: String
    var excerpt: String
    var cancelLabel: String
    var open: (() -> Void)?
    var cancel: () -> Void
    @Environment(AppModel.self) private var model

    private var label: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(model.appearance.accent.color).frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption.weight(.semibold))
                if !excerpt.isEmpty { Text(excerpt).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    var body: some View {
        HStack(spacing: 10) {
            if let open { Button(action: open) { label }.buttonStyle(.plain) } else { label }
            Button(action: cancel) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .background(.primary.opacity(0.08), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain).help(cancelLabel).accessibilityLabel(cancelLabel)
        }
        .padding(.leading, 14).padding(.trailing, 12)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }
}

/// Goes back to the newest message, and says how many arrived since the reader left it.
struct NewestMessageButton: View {
    var fresh: Int
    var action: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        if fresh == 0 {
            button(.primary).composerGlass(in: Capsule())
        } else {
            let accent = model.appearance.accent
            button(accent == .monochrome ? Color(nsColor: .windowBackgroundColor) : accent.contrastingForeground)
                .background(accent.color, in: Capsule())
        }
    }

    private func button(_ color: Color) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down").font(.system(size: 11, weight: .bold))
                Text(fresh == 0 ? LocalizedString.string("chat.timeline.returnToLatest") : LocalizedString.string("chat.timeline.newMessages", fresh))
                    .font(.callout.weight(fresh == 0 ? .medium : .semibold)).monospacedDigit()
            }
            .foregroundStyle(color)
            .padding(.horizontal, 14)
            .frame(height: LayoutMetrics.control)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
