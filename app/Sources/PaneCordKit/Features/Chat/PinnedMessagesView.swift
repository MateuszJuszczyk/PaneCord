import SwiftUI

struct PinnedMessagesView: View {
    let channel: Snowflake
    let service: any DiscordClientService
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model
    @State private var messages: [Message] = []
    @State private var loading = true
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Pinned Messages").font(.headline).padding()
            Divider()
            if loading {
                ProgressView("Loading pinned messages…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error {
                VStack(spacing: 12) {
                    Text("Couldn’t load pinned messages").font(.headline)
                    Text(error).foregroundStyle(.secondary)
                    Button("Retry") { retry += 1 }
                }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if messages.isEmpty {
                ContentUnavailableView("No pinned messages", systemImage: "pin", description: Text("Messages pinned in this channel will appear here."))
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(messages) { message in
                            MessageRowView(item: .message(message, groupStart: true), context: RowContext(
                                density: model.appearance.density, accent: model.appearance.accent,
                                meID: model.currentUser?.id, roleColors: [:], displayNames: [:]), actions: nil)
                            .padding(.bottom, 8)
                            .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
                            Button("Jump to message", systemImage: "arrow.turn.down.right") {
                                dismiss()
                                Task { await model.openSearchResult(message) }
                            }
                        }
                    }.padding()
                }
            }
        }
        .frame(width: 420, height: 520)
        .task(id: retry) {
            loading = true
            error = nil
            do {
                let result = try await service.pins(channel: channel)
                try Task.checkCancellation()
                messages = result
            } catch {
                if Task.isCancelled { return }
                self.error = ServiceErrorMessage.text(error)
            }
            loading = false
        }
    }
}
