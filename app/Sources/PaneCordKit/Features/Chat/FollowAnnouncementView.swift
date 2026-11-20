import SwiftUI

/// Picks the channel an announcement channel is followed into, and lists the channels that
/// already follow it so a follow can be undone.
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

    /// The channels that already follow this one, as the server last reported them.
    private var followers: [ChannelFollower] {
        model.channelFollowers[channel.id] ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(LocalizedString.string("announcement.follow.title", channel.name))
                    .font(.headline)
                Spacer()
                Button(LocalizedString.string("announcement.follow.cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Text(LocalizedString.string("announcement.follow.detail"))
                .font(.caption)
                .foregroundStyle(.secondary)
            if candidates.isEmpty {
                ContentUnavailableView(
                    LocalizedString.string("announcement.follow.noTargetsTitle"),
                    systemImage: "number",
                    description: Text(LocalizedString.string("announcement.follow.noTargetsDetail")))
                    .frame(minHeight: 120)
            } else {
                Picker(LocalizedString.string("announcement.follow.targetLabel"), selection: $target) {
                    Text(LocalizedString.string("announcement.follow.chooseTarget"))
                        .tag(Optional<Snowflake>.none)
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
                Button(LocalizedString.string("announcement.follow.confirm")) { follow() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(target == nil || isFollowing)
            }
            Divider()
            followerSection
        }
        .padding(16)
        .frame(width: 380)
        .task(id: channel.id) { await model.loadChannelFollowers(channel.id) }
    }

    /// The channels that already follow this one, each with a control that undoes the follow.
    @ViewBuilder private var followerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(LocalizedString.string("announcement.followers.section"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if model.isLoadingChannelFollowers {
                    ProgressView().controlSize(.mini)
                }
                Spacer(minLength: 0)
            }
            if followers.isEmpty {
                Text(LocalizedString.string("announcement.followers.empty"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(followers) { follower in
                    HStack(spacing: 6) {
                        Text(followerLabel(follower)).font(.callout)
                        Spacer(minLength: 0)
                        if model.unfollowingWebhooks.contains(follower.webhookID) {
                            ProgressView().controlSize(.mini)
                        } else {
                            Button(LocalizedString.string("announcement.followers.remove")) {
                                Task { await model.unfollowChannel(channel.id, webhook: follower.webhookID) }
                            }
                            .controlSize(.small)
                            .accessibilityLabel(LocalizedString.string(
                                "announcement.followers.removeFor", followerLabel(follower)))
                        }
                    }
                }
            }
            if let failure = model.channelFollowersError {
                Text(failure).font(.caption).foregroundStyle(.red)
            }
        }
    }

    /// A follower's channel name when the guild still knows it, otherwise its webhook name, and
    /// finally the raw id, so a follower is never an empty row.
    private func followerLabel(_ follower: ChannelFollower) -> String {
        if let id = follower.channelID,
           let known = (model.channelsByGuild[channel.guildID] ?? []).first(where: { $0.id == id }) {
            return "#\(known.name)"
        }
        if let name = follower.name, !name.isEmpty { return name }
        if let id = follower.channelID { return "#\(id)" }
        return String(follower.webhookID)
    }

    private func follow() {
        guard let target, !isFollowing else { return }
        isFollowing = true
        error = nil
        Task {
            if await model.followAnnouncementChannel(channel.id, into: target) {
                await model.loadChannelFollowers(channel.id)
                dismiss()
            } else {
                error = model.announcementError
                    ?? LocalizedString.string("announcement.follow.failed")
                isFollowing = false
            }
        }
    }
}
