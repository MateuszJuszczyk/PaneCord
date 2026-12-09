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
                            MessageRowView(item: .message(message, groupStart: true), context: RowContext(
                                density: model.appearance.density, accent: model.appearance.accent,
                                meID: model.currentUser?.id, roleColors: [:], displayNames: [:],
                                display: MessageDisplayPreferences(model.userSettings), developerMode: model.developerMode, scope: model.scope,
                                type: Typography.shared.style), actions: nil)
                            .padding(.bottom, 8)
                            .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
                            HStack(spacing: 12) {
                                Button(LocalizedString.string("chat.pins.jump"), systemImage: "arrow.turn.down.right") {
                                    dismiss()
                                    Task { await model.openSearchResult(message) }
                                }
                                Button(LocalizedString.string("chat.pins.unpin"), systemImage: "pin.slash") { unpin(message) }
                                    .disabled(unpinning.contains(message.id))
                            }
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
