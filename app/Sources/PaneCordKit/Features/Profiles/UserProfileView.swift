import AppKit
import SwiftUI

/// Owns its presentation locally so it also works in independently hosted message rows.
struct UserProfileButton: View {
    var user: User
    var member: Member? = nil
    var size: CGFloat
    var showsStatus = false
    var statusRing: Color = .clear
    var loadProfile: (() async -> UserProfile?)? = nil
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            AvatarView(user: user, size: size, showsStatus: showsStatus, statusRing: statusRing)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show profile for \(member?.displayName ?? user.displayName)" + (member == nil ? "" : ", \(user.status.label)"))
        .help("Show profile")
        .popover(isPresented: $isPresented, arrowEdge: .trailing) {
            UserProfileView(user: user, member: member, loadProfile: loadProfile)
        }
        .onChange(of: user.id) { _, _ in isPresented = false }
    }
}

struct UserProfileView: View {
    var user: User
    var member: Member? = nil
    var loadProfile: (() async -> UserProfile?)? = nil
    @State private var profile: UserProfile?
    @State private var isLoading = false
    @State private var loadError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                AvatarView(user: user, size: 56, showsStatus: true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(displayName)
                        .font(.headline)
                        .foregroundStyle(member?.colorRole?.color.map { Color(rgb: $0) } ?? .primary)
                        .textSelection(.enabled)
                    if member?.nickname != nil && member?.displayName != user.displayName {
                        Text(user.displayName).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Text("@\(user.username)").font(.subheadline).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    if user.isBot {
                        Text("APP").font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }

            if let profile, let pronouns = profile.pronouns, !pronouns.isEmpty {
                Text(pronouns).font(.callout).foregroundStyle(.secondary)
            }
            if let profile, let bio = profile.bio, !bio.isEmpty {
                Text(bio).font(.callout).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else if isLoading {
                HStack { ProgressView().controlSize(.small); Text("Loading profile…").font(.caption) }
            } else if let loadError {
                Text(loadError).font(.caption).foregroundStyle(.secondary)
            }

            if user.status != .unknown || !user.activities.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    if user.status != .unknown {
                        HStack(spacing: 6) {
                            StatusDot(status: user.status, size: 9)
                            Text(user.status.label)
                        }
                        .font(.callout)
                    }
                    ForEach(Array(user.activities.enumerated()), id: \.offset) { _, activity in
                        Text(activity).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if let member, !member.roles.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Roles").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(member.roles) { role in
                                HStack(spacing: 6) {
                                    Circle().fill(role.color.map { Color(rgb: $0) } ?? Color.secondary)
                                        .frame(width: 7, height: 7)
                                    Text(role.name).font(.callout)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 120)
                }
            }

            if let profile {
                if !profile.mutualGuilds.isEmpty || (profile.mutualFriendsCount ?? 0) > 0 {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Mutuals").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        if let count = profile.mutualFriendsCount, count > 0 {
                            Text("\(count) mutual friend\(count == 1 ? "" : "s")").font(.callout)
                        }
                        ForEach(profile.mutualGuilds.prefix(5), id: \.id) { guild in
                            Text(guild.name ?? "Server \(guild.id)").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                if !profile.connectedAccounts.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Connections").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(profile.connectedAccounts, id: \.self) { account in
                            HStack(spacing: 4) {
                                Text(account.name ?? account.id).font(.callout)
                                if account.verified {
                                    Image(systemName: "checkmark.seal.fill").font(.caption).foregroundStyle(.blue)
                                }
                            }
                        }
                    }
                }
            }

            Divider()
            Button("Copy User ID", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(String(user.id), forType: .string)
            }
            .controlSize(.small)
        }
        .padding(16)
        .frame(width: 280, alignment: .leading)
        .task { await load() }
    }

    private var displayName: String {
        profile?.guildNick ?? member?.displayName ?? user.displayName
    }

    private func load() async {
        guard let loadProfile, profile == nil, !isLoading else { return }
        isLoading = true
        loadError = nil
        let value = await loadProfile()
        isLoading = false
        if let value { profile = value }
        else { loadError = "Full profile is unavailable." }
    }
}
