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

    var body: some View {
        Group {
            if let channelID = model.selectedChannelID {
                let timeline = model.timeline(for: channelID)
                ZStack(alignment: .bottom) {
                    MessageListView(channelID: channelID, items: timeline.items, revision: timeline.revision, change: timeline.lastChange,
                                    context: rowContext, topInset: topInset, bottomInset: overlayHeight, actions: actions, focus: timeline.focus) {
                        Task { await timeline.loadOlder() }
                    }
                    .overlay(alignment: .top) {
                        if timeline.isLoadingOlder {
                            ProgressView().controlSize(.small).padding(8)
                        }
                    }

                    // The typing indicator floats just above the composer in constant reserved
                    // space, so it never changes the composer position or the list insets.
                    Composer(channelID: channelID, placeholder: placeholder, replyState: replyState, editState: editState)
                        .disabled(timeline.contextTarget != nil)
                        .overlay(alignment: .topLeading) {
                            TypingIndicator(users: model.typingUsers[channelID] ?? [])
                                .padding(.leading, 12)
                                .offset(y: -LayoutMetrics.typingIndicatorHeight - 4)
                        }
                        .padding(.horizontal, LayoutMetrics.columnInset)
                        .padding(.bottom, LayoutMetrics.bottomBarInset)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                            overlayHeight = $0 + LayoutMetrics.typingIndicatorHeight
                        }
                }
                .confirmationDialog("Delete this message?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                    Button("Delete Message", role: .destructive) {
                        guard let message = deleting, model.selectedChannelID == channelID, let user = model.currentUser else { return }
                        deleting = nil
                        Task { await timeline.delete(id: message.id, authorID: user.id) }
                    }
                    Button("Cancel", role: .cancel) { deleting = nil }
                } message: { Text("This cannot be undone.") }
                .safeAreaInset(edge: .top, spacing: 0) {
                    if let target = timeline.contextTarget {
                        HStack {
                            if timeline.isLoadingContext { ProgressView().controlSize(.small) }
                            Text("Message context — return to latest to send").font(.caption)
                            Spacer()
                            Button("Retry") { Task { await timeline.jump(to: target) } }
                                .disabled(timeline.isLoadingContext)
                            Button("Return to latest") { Task { await timeline.returnToLatest() } }
                        }.padding(8).background(.regularMaterial)
                    }
                    if timeline.isHistoryCapped {
                        Text("History limit reached (\(timeline.messageLimit) messages). Reopen the channel to return to recent messages.")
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
                .onAppear {
                    replyState.switchChannel(channelID)
                    editState.switchChannel(channelID)
                    deleting = nil
                    actions.retry = { nonce in Task { await timeline.retry(nonce: nonce) } }
                    actions.reply = { message in replyState.select(message, channelID: channelID) }
                    actions.edit = { message in
                        guard model.selectedChannelID == channelID, message.author.id == model.currentUser?.id else { return }
                        editState.select(message, channelID: channelID)
                    }
                    actions.delete = { message in
                        guard model.selectedChannelID == channelID, message.channelID == channelID, message.author.id == model.currentUser?.id else { return }
                        deleting = message
                    }
                }
                .onChange(of: channelID) {
                    replyState.switchChannel(channelID)
                    editState.switchChannel(channelID)
                    deleting = nil
                    actions.retry = { nonce in Task { await timeline.retry(nonce: nonce) } }
                    actions.reply = { message in replyState.select(message, channelID: channelID) }
                    actions.edit = { message in
                        guard model.selectedChannelID == channelID, message.author.id == model.currentUser?.id else { return }
                        editState.select(message, channelID: channelID)
                    }
                    actions.delete = { message in
                        guard model.selectedChannelID == channelID, message.channelID == channelID, message.author.id == model.currentUser?.id else { return }
                        deleting = message
                    }
                }
            } else {
                ContentUnavailableView("No channel selected", systemImage: "bubble.left.and.bubble.right", description: Text("Pick a channel from the sidebar."))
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
    }

    private var placeholder: String {
        if let channel = model.selectedChannel { return "Message #\(channel.name)" }
        if let dm = model.selectedPrivateChannel { return "Message \(dm.isGroup ? dm.displayName : "@" + dm.displayName)" }
        return "Message"
    }

    private var rowContext: RowContext {
        let members = model.currentMembers
        var colors: [Snowflake: UInt32] = [:]
        var names: [Snowflake: String] = [:]
        for member in members {
            if let color = member.colorRole?.color { colors[member.id] = color }
            if let nick = member.nickname { names[member.id] = nick }
        }
        return RowContext(density: model.appearance.density, accent: model.appearance.accent, meID: model.currentUser?.id, roleColors: colors, displayNames: names)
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
    @FocusState private var focused: Bool
    @Namespace private var glass

    private var canSend: Bool { ComposerInput.canSubmit(activeText, saving: editState.saving) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if editState.message != nil {
                HStack {
                    Text("Editing message").font(.caption.weight(.semibold))
                    Spacer()
                    Button("Cancel") { editState.cancel() }.controlSize(.small)
                }.padding(.horizontal, 14)
            } else if let reply = replyState.reply {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Replying to \(reply.author.displayName)").font(.caption.weight(.semibold))
                        Text(reply.excerpt.isEmpty && reply.hasMedia ? "Attachment" : SpoilerParser.preview(reply.excerpt, mayBeTruncated: true).replacingOccurrences(of: "\n", with: " "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button { replyState.cancel() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).help("Cancel reply").accessibilityLabel("Cancel reply")
                }.padding(.horizontal, 14)
            }
        GlassEffectContainer(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                HStack(alignment: .bottom, spacing: 8) {
                    ComposerIcon(symbol: "plus.circle.fill", help: "Upload a file")
                    TextField(placeholder, text: activeDraft, selection: activeSelection, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14.5))
                        .lineLimit(1...6)
                        .focused($focused)
                        .disabled(editState.saving)
                        .padding(.vertical, 10)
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
                            case .submit: send()
                            }
                            return .handled
                        }
                        .onSubmit(send)
                    ComposerIcon(symbol: "gift", help: "Send a gift")
                    Menu {
                        Button("Convert custom emoji to image links") {
                            if let converted = EmojiLinkConversion.convert(activeText) {
                                activeDraft.wrappedValue = converted
                                focused = true
                            }
                        }
                        .disabled(editState.saving || EmojiLinkConversion.convert(activeText) == nil)
                        Text("Unavailable with code, spoilers or Markdown links.")
                    } label: {
                        Image(systemName: "face.smiling")
                            .font(.system(size: 17))
                            .foregroundStyle(.secondary)
                            .frame(width: LayoutMetrics.control, height: LayoutMetrics.control)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Emoji tools: convert typed custom emoji to image links")
                    .accessibilityLabel("Emoji tools")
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
                    .help("Send (Return)")
                    .accessibilityLabel("Send message")
                }
            }
            .animation(.smooth(duration: 0.25), value: canSend)
        }
        }
        .onChange(of: editState.generation) { input.reset(); if editState.message != nil { focused = true } }
        .onChange(of: replyState.generation) { if replyState.reply != nil { focused = true } }
        .onKeyPress(.escape) {
            if editState.message != nil { editState.cancel(); return .handled }
            guard replyState.reply != nil else { return .ignored }
            replyState.cancel()
            return .handled
        }
        .onAppear { focused = true }
        .onChange(of: channelID) { input.reset(); draft = ""; focused = true }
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
        input.reset()
        draft = ""
        let token = replyState.generation
        let replyID = replyState.reply?.messageID
        Task {
            if await timeline.send(text, author: author, replyTo: replyID) {
                replyState.complete(generation: token, channelID: channelID)
            }
        }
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
        .help("\(help) — Not available yet")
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
        var result = AttributedString()
        func bold(_ s: String) -> AttributedString { var a = AttributedString(s); a.font = .system(size: 11.5, weight: .semibold); return a }
        switch names.count {
        case 1: result = bold(names[0]) + AttributedString(" is typing…")
        case 2: result = bold(names[0]) + AttributedString(" and ") + bold(names[1]) + AttributedString(" are typing…")
        case 0: result = AttributedString(" ")
        default: result = AttributedString("Several people are typing…")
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
        .popover(isPresented: $showsTopic, arrowEdge: .bottom) {
            if let topic {
                Text(topic).font(.callout).textSelection(.enabled).padding(14).frame(maxWidth: 360, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .help(topic ?? "")
        .accessibilityElement(children: .combine)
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
                    Text(dm.isGroup ? "\(dm.recipients.count + 1) members" : (dm.recipients.first?.status.label ?? ""))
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
