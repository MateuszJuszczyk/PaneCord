import SwiftUI

struct PinnedMessagesView: View {
    let channel: Snowflake
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @State private var messages: [Message] = []
    @State private var loading = true
    @State private var error: String?
    @State private var actionError: String?
    @State private var unpinning: Set<Snowflake> = []
    @State private var retry = 0

    var body: some View {
        let phaseKey = "\(loading)|\(error ?? "")|\(messages.isEmpty)"
        VStack(alignment: .leading, spacing: 0) {
            Text(LocalizedString.string("chat.pins.title")).font(.headline).padding()
            Divider()
            if loading {
                ProgressView(LocalizedString.string("chat.pins.loading")).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            } else if let error {
                VStack(spacing: 12) {
                    Text(LocalizedString.string("chat.pins.loadFailed")).font(.headline)
                    Text(error).foregroundStyle(.secondary)
                    Button(LocalizedString.string("common.retry")) { retry += 1 }
                }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            } else if messages.isEmpty {
                ContentUnavailableView(LocalizedString.string("chat.pins.emptyTitle"), systemImage: "pin", description: Text(LocalizedString.string("chat.pins.emptyBody")))
                    .transition(.opacity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        if let actionError {
                            Text(actionError).font(.callout).foregroundStyle(.red)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .transition(.opacity)
                        }
                        ForEach(messages) { message in
                            VStack(alignment: .leading, spacing: 8) {
                                MessageRowView(item: .message(Self.pinned(message), groupStart: true), context: RowContext(
                                    density: model.appearance.density, accent: model.appearance.accent,
                                    meID: model.currentUser?.id, roleColors: [:], displayNames: [:],
                                    display: MessageDisplayPreferences(model.userSettings), developerMode: model.developerMode, scope: model.scope,
                                    type: Typography.shared.style), actions: nil)
                                HStack(spacing: 8) {
                                    Button(LocalizedString.string("chat.pins.jump"), systemImage: "arrow.turn.down.right") {
                                        dismiss()
                                        Task { await model.openSearchResult(message) }
                                    }
                                    Button(LocalizedString.string("chat.pins.unpin"), systemImage: "pin.slash") { unpin(message) }
                                        .disabled(unpinning.contains(message.id))
                                }
                                .controlSize(.small)
                                .padding(.leading, LayoutMetrics.columnInset + DensityMetrics(model.appearance.density).avatar + 12)
                            }
                            .padding(.bottom, 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.primary.opacity(0.04))
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                    }.padding()
                    .paneMotion(value: actionError, duration: 0.18)
                }.transition(.opacity)
            }
        }
        .paneMotion(value: phaseKey, duration: 0.18)
        .frame(width: 420, height: 520)
        .task(id: retry) {
            loading = true
            error = nil
            actionError = nil
            let pins = await model.refreshPins(channel: channel)
            if Task.isCancelled { return }
            if let pins { messages = pins } else { error = model.pinError }
            loading = false
        }
    }

    /// A pin as its card shows it: without the band that marks a mention of you in the chat,
    /// which would run across the card.
    private static func pinned(_ message: Message) -> Message {
        var shown = message
        shown.mentionsMe = false
        return shown
    }

    /// Removes the row only once the service confirms the unpin.
    private func unpin(_ message: Message) {
        guard !unpinning.contains(message.id) else { return }
        unpinning.insert(message.id)
        actionError = nil
        Task {
            await model.setPinned(message, pinned: false)
            unpinning.remove(message.id)
            if let failure = model.pinError {
                actionError = failure
            } else {
                messages.removeAll { $0.id == message.id }
            }
        }
    }
}
