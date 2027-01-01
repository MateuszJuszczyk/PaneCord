import AppKit
import SwiftUI

/// The invites that point at one channel, with a form that creates another. A guild-wide
/// list is available from the server menu, which passes no channel.
struct InvitesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// The channel the list is scoped to. Nil lists the whole guild.
    var channel: Snowflake?
    var guild: Snowflake
    @State private var loading = true
    @State private var retry = 0
    @State private var lifetime: InviteLifetime = .oneDay
    @State private var uses: InviteUseLimit = .unlimited
    @State private var temporary = false
    @State private var creating = false
    @State private var revoking: String?
    @State private var copied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string(channel == nil ? "members.invites.guildTitle" : "members.invites.title"))
                    .font(.headline)
                Spacer()
                Button(LocalizedString.string("members.invites.done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if loading {
                ProgressView(LocalizedString.string("members.invites.loading"))
                    .frame(maxWidth: .infinity, alignment: .center)
            } else if invites.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "person.badge.plus").font(.title2).foregroundStyle(.secondary).frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.inviteError ?? LocalizedString.string("members.invites.empty")).font(.callout.weight(.medium))
                        if model.inviteError == nil {
                            Text(LocalizedString.string("members.invites.emptyHint")).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 6)
                if model.inviteError != nil {
                    Button(LocalizedString.string("members.invites.tryAgain")) { retry += 1 }.controlSize(.small)
                }
            } else {
                SheetScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(invites) { invite in row(invite) }
                    }
                }
                .frame(height: 260)
                if let error = model.inviteError {
                    HStack(spacing: 8) {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                        Button(LocalizedString.string("members.invites.tryAgain")) { retry += 1 }.controlSize(.small)
                    }
                }
            }
            if channel != nil {
                Divider()
                createForm
            }
        }
        .padding(16)
        .frame(width: 480)
        .task(id: retry) { await load() }
    }

    private var invites: [ChannelInvite] {
        if let channel { return model.invitesByChannel[channel] ?? [] }
        return model.guildInvitesByGuild[guild] ?? []
    }

    private func row(_ invite: ChannelInvite) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(invite.url?.absoluteString ?? invite.code)
                    .font(.callout)
                    .monospaced()
                    .textSelection(.enabled)
                    .foregroundStyle(invite.isActive ? .primary : .secondary)
                HStack(spacing: 6) {
                    Text(invite.usesText)
                    Text("·")
                    Text(invite.expiryText)
                    if invite.temporary {
                        Text("·")
                        Text(LocalizedString.string("members.invites.temporaryBadge"))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if let inviter = invite.inviter {
                    Text(LocalizedString.string("members.invites.invitedBy", inviter.displayName))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Button(copied == invite.code
                   ? LocalizedString.string("members.invites.copied")
                   : LocalizedString.string("members.invites.copy")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(invite.url?.absoluteString ?? invite.code, forType: .string)
                copied = invite.code
            }
            .controlSize(.small)
            Button(LocalizedString.string("members.invites.revoke"), role: .destructive) {
                Task { await revoke(invite) }
            }
            .controlSize(.small)
            .disabled(revoking != nil)
        }
        .padding(.vertical, 3)
    }

    private var createForm: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(LocalizedString.string("members.invites.createSection"))
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Menu(lifetime.title) {
                    ForEach(InviteLifetime.allCases) { value in
                        Button(value.title) { lifetime = value }
                    }
                }
                .controlSize(.small)
                Menu(uses.title) {
                    ForEach(InviteUseLimit.allCases) { value in
                        Button(value.title) { uses = value }
                    }
                }
                .controlSize(.small)
                Toggle(LocalizedString.string("members.invites.temporary"), isOn: $temporary)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                Spacer(minLength: 0)
                Button(LocalizedString.string("members.invites.create")) { Task { await create() } }
                    .controlSize(.small)
                    .disabled(creating)
            }
            Text(LocalizedString.string("members.invites.temporaryHint"))
                .font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func load() async {
        loading = true
        if let channel {
            await model.loadChannelInvites(channel: channel)
        } else {
            await model.loadGuildInvites(guild: guild)
        }
        loading = false
    }

    private func create() async {
        guard let channel else { return }
        creating = true
        await model.createInvite(channel: channel, maxAge: lifetime.rawValue, maxUses: uses.rawValue,
                                 temporary: temporary)
        creating = false
    }

    private func revoke(_ invite: ChannelInvite) async {
        revoking = invite.code
        await model.revokeInvite(invite.code)
        revoking = nil
    }
}
