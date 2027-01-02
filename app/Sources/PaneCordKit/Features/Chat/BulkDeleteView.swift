import SwiftUI

/// Delete several messages from one channel in a single request. Discord's own client
/// selects inline; this sheet lists the loaded messages with checkboxes instead, because
/// the message list has no multi-select mode.
struct BulkDeleteView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var channel: Channel
    @State private var selected: Set<Snowflake> = []
    @State private var confirming = false
    @State private var deleting = false
    @State private var deleted: Int?

    /// Discord's ceiling for one bulk delete.
    private static let limit = 100

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("chat.bulkDelete.title", channel.name)).font(.headline)
                Spacer()
                Button(LocalizedString.string("chat.bulkDelete.done")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Divider()
            if let deleted {
                Text(LocalizedString.string("chat.bulkDelete.deleted", deleted))
                    .font(.callout).foregroundStyle(.secondary)
            } else if candidates.isEmpty {
                Text(LocalizedString.string("chat.bulkDelete.empty"))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(LocalizedString.string("chat.bulkDelete.explainer"))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                SheetScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(candidates) { message in row(message) }
                    }
                }
                .frame(height: 280)
                HStack(spacing: 8) {
                    Button(LocalizedString.string("chat.bulkDelete.selectAll")) {
                        selected = Set(candidates.prefix(Self.limit).map(\.id))
                    }
                    .controlSize(.small)
                    .disabled(selected.count == min(candidates.count, Self.limit))
                    Button(LocalizedString.string("chat.bulkDelete.clear")) { selected.removeAll() }
                        .controlSize(.small)
                        .disabled(selected.isEmpty)
                    Spacer(minLength: 0)
                    Text(LocalizedString.string("chat.bulkDelete.count", selected.count))
                        .font(.caption).foregroundStyle(.secondary)
                    Button(LocalizedString.string("chat.bulkDelete.delete"), role: .destructive) {
                        confirming = true
                    }
                    .controlSize(.small)
                    .disabled(selected.count < 2 || deleting)
                }
            }
            if let error = timeline.lastError {
                Text(error).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 520, alignment: .leading)
        .confirmationDialog(LocalizedString.string("chat.bulkDelete.confirmTitle", selected.count),
                            isPresented: $confirming, titleVisibility: .visible) {
            Button(LocalizedString.string("chat.bulkDelete.delete"), role: .destructive) {
                Task { await delete() }
            }
            Button(LocalizedString.string("chat.bulkDelete.cancel"), role: .cancel) {}
        } message: {
            Text(LocalizedString.string("chat.bulkDelete.confirmDetail"))
        }
    }

    private var timeline: ChannelTimeline { model.timeline(for: channel.id) }

    /// The newest sent messages, oldest first, capped at Discord's ceiling.
    private var candidates: [Message] {
        Array(timeline.messages.filter { $0.delivery == .sent }.suffix(Self.limit))
    }

    private func row(_ message: Message) -> some View {
        Button {
            if selected.contains(message.id) { selected.remove(message.id) }
            else if selected.count < Self.limit { selected.insert(message.id) }
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: selected.contains(message.id) ? "checkmark.square.fill" : "square")
                    .foregroundStyle(selected.contains(message.id) ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(message.author.displayName).font(.caption.weight(.semibold))
                        Text(message.timestamp.localized(date: .abbreviated, time: .shortened))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Text(message.content.isEmpty
                         ? LocalizedString.string("chat.bulkDelete.attachmentOnly")
                         : message.content)
                        .font(.callout)
                        .lineLimit(2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plainHand)
        .disabled(deleting)
    }

    private func delete() async {
        deleting = true
        let count = await timeline.bulkDelete(ids: Array(selected))
        deleting = false
        selected.removeAll()
        if count > 0 { deleted = count }
    }
}
