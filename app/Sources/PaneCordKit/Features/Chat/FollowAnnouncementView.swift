import SwiftUI

/// Picks the channel an announcement channel is followed into.
struct FollowAnnouncementView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var channel: Channel
    @State private var target: Snowflake?
    @State private var isFollowing = false
    @State private var error: String?

    /// The guild's text channels, in sidebar order. The source channel cannot follow itself.
    private var candidates: [Channel] {
        (model.channelsByGuild[channel.guildID] ?? [])
            .filter { $0.kind == .text && $0.id != channel.id }
            .sorted { $0.position < $1.position }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Follow #\(channel.name)").font(.headline)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Published messages are posted into the channel you pick.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if candidates.isEmpty {
                ContentUnavailableView("No text channels", systemImage: "number",
                                       description: Text("This server has no other text channel to follow into."))
                    .frame(minHeight: 120)
            } else {
                Picker("Post into", selection: $target) {
                    Text("Choose a channel").tag(Optional<Snowflake>.none)
                    ForEach(candidates) { candidate in
                        Text("#\(candidate.name)").tag(Optional(candidate.id))
                    }
                }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack {
                if isFollowing { ProgressView().controlSize(.small) }
                Spacer()
                Button("Follow") { follow() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(target == nil || isFollowing)
            }
        }
        .padding(16)
        .frame(width: 380)
    }

    private func follow() {
        guard let target, !isFollowing else { return }
        isFollowing = true
        error = nil
        Task {
            if await model.followAnnouncementChannel(channel.id, into: target) {
                dismiss()
            } else {
                error = model.announcementError ?? "Could not follow this channel. Try again."
                isFollowing = false
            }
        }
    }
}
