import SwiftUI

struct ProfileMutualsView: View {
    let profile: UserProfile

    private let friendRowHeight: CGFloat = 36
    private let serverRowHeight: CGFloat = 24

    var body: some View {
        if !profile.mutualFriends.isEmpty || (profile.mutualFriendsCount ?? 0) > 0 {
            VStack(alignment: .leading, spacing: 4) {
                Text(friendHeading)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                if !profile.mutualFriends.isEmpty {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(profile.mutualFriends) { friend in
                                friendRow(friend)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: min(CGFloat(profile.mutualFriends.count), 3.5) * friendRowHeight)
                }
            }
        }

        if !profile.mutualGuilds.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(LocalizedString.string("profile.mutualServersSection"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(profile.mutualGuilds, id: \.id) { guild in
                            let name = guild.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            let label = name.isEmpty
                                ? LocalizedString.string("profile.serverFallback", String(guild.id))
                                : name
                            Text(label)
                                .font(.callout)
                                .lineLimit(1)
                                .help(label)
                                .frame(height: serverRowHeight)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: min(CGFloat(profile.mutualGuilds.count), 4.5) * serverRowHeight)
            }
        }
    }

    private var friendHeading: String {
        guard let count = profile.mutualFriendsCount, count >= max(1, profile.mutualFriends.count) else {
            return LocalizedString.string("profile.mutualsSection")
        }
        return count == 1
            ? LocalizedString.string("profile.mutualFriends.one")
            : LocalizedString.string("profile.mutualFriends.other", count)
    }

    private func friendRow(_ friend: User) -> some View {
        let displayName = friend.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let username = friend.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let handle = username.isEmpty ? nil : "@\(username)"
        let label = displayName.isEmpty
            ? handle ?? LocalizedString.string("profile.mutualFriendFallback", String(friend.id))
            : displayName

        return HStack(spacing: 8) {
            AvatarView(user: friend, size: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.callout)
                    .help(label)
                if let handle, !displayName.isEmpty, displayName != username {
                    Text(handle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help(handle)
                }
            }
            .lineLimit(1)
        }
        .frame(height: friendRowHeight)
        .accessibilityElement(children: .combine)
    }
}
