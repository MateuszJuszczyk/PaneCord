import SwiftUI

/// Detail column: content surface with the AppKit message list and a floating glass composer.
struct ChatView: View {
    @Environment(AppModel.self) private var model
    @State private var overlayHeight: CGFloat = 96
    @State private var topInset: CGFloat = 52
    @State private var actions = RowActions()

    var body: some View {
        Group {
            if let channelID = model.selectedChannelID {
                let timeline = model.timeline(for: channelID)
                ZStack(alignment: .bottom) {
                    MessageListView(channelID: channelID, items: timeline.items, revision: timeline.revision, change: timeline.lastChange,
                                    context: rowContext, topInset: topInset, bottomInset: overlayHeight, actions: actions) {
                        Task { await timeline.loadOlder() }
                    }
                    .ignoresSafeArea(.container, edges: .top)
                    .overlay(alignment: .top) {
                        if timeline.isLoadingOlder {
                            ProgressView().controlSize(.small).padding(8)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Composer(channelID: channelID, placeholder: placeholder)
                        TypingIndicator(users: model.typingUsers[channelID] ?? [])
                            .padding(.leading, 18)
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { overlayHeight = $0 + 8 }
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    if let error = timeline.lastError {
                        HStack {
                            Text(error).font(.callout).textSelection(.enabled)
                            Spacer()
                            Button("Ponów") { Task { await timeline.refreshLatest() } }
                        }.padding(12).background(.bar)
                    }
                }
                .onAppear { actions.retry = { nonce in Task { await timeline.retry(nonce: nonce) } } }
                .onChange(of: channelID) { actions.retry = { nonce in Task { await timeline.retry(nonce: nonce) } } }
            } else {
                ContentUnavailableView("No channel selected", systemImage: "bubble.left.and.bubble.right", description: Text("Pick a channel from the sidebar."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { topInset = $0 }
        .background { Color.contentSurface.ignoresSafeArea() }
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
    @State private var draft = ""
    @FocusState private var focused: Bool
    @Namespace private var glass

    private var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(alignment: .bottom, spacing: 10) {
                HStack(alignment: .bottom, spacing: 6) {
                    ComposerIcon(symbol: "plus.circle.fill", help: "Upload a file")
                    TextField(placeholder, text: $draft, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14.5))
                        .lineLimit(1...6)
                        .focused($focused)
                        .padding(.vertical, 7)
                        .onKeyPress(.return, phases: .down) { press in
                            if press.modifiers.contains(.shift) || press.modifiers.contains(.option) {
                                draft.append("\n")
                            } else {
                                send()
                            }
                            return .handled
                        }
                        .onSubmit(send)
                    ComposerIcon(symbol: "gift", help: "Send a gift")
                    ComposerIcon(symbol: "face.smiling", help: "Emoji")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(minHeight: 44)
                .glassEffect(.regular, in: .rect(cornerRadius: 22))
                .glassEffectID("field", in: glass)

                if canSend {
                    Button(action: send) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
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
        .onAppear { focused = true }
        .onChange(of: channelID) { draft = ""; focused = true }
    }

    private func send() {
        let text = draft
        guard canSend else { return }
        draft = ""
        Task { await model.send(text) }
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
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

struct TypingIndicator: View {
    var users: [User]
    var body: some View {
        HStack(spacing: 6) {
            if !users.isEmpty {
                TypingDots()
                Text(label).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                    .transition(.opacity)
            }
        }
        .frame(height: 16)
        .animation(.easeInOut(duration: 0.2), value: users)
        .accessibilityLabel(users.isEmpty ? Text("") : Text(label))
    }
    private var label: AttributedString {
        let names = users.map(\.displayName)
        var result = AttributedString()
        func bold(_ s: String) -> AttributedString { var a = AttributedString(s); a.font = .system(size: 11.5, weight: .semibold); return a }
        switch names.count {
        case 1: result = bold(names[0]) + AttributedString(" is typing…")
        case 2: result = bold(names[0]) + AttributedString(" and ") + bold(names[1]) + AttributedString(" are typing…")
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
