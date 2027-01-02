import SwiftUI

/// Join a server from an invite link. Resolution and joining are separate explicit steps.
struct JoinServerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var input: String
    @State private var preview: InvitePreview?
    @State private var isResolving = false
    @State private var isJoining = false
    @State private var error: String?

    /// A code a deep link supplied seeds the field, so the sheet opens ready to look it up.
    init(initialCode: String? = nil) {
        _input = State(initialValue: initialCode ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(LocalizedString.string("sidebar.join.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("common.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(LocalizedString.string("sidebar.join.hint"))
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                TextField("https://discord.gg/…", text: $input)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { resolve() }
                Button(LocalizedString.string("sidebar.join.lookUp")) { resolve() }
                    .disabled(code == nil || isResolving || isJoining)
            }
            if isResolving {
                HStack { ProgressView().controlSize(.small); Text(LocalizedString.string("sidebar.join.resolving")).font(.callout) }
            }
            if let preview {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        MediaImage(url: preview.guildIconURL, size: 44, initials: initials(preview.guildName))
                            .clipShape(RoundedRectangle(cornerRadius: LayoutMetrics.innerRadius(LayoutMetrics.cardRadius, inset: 12), style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(preview.guildName ?? LocalizedString.string("invite.card.unknownServer")).font(.headline)
                            if let channel = preview.channelName {
                                Text("#\(channel)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if let description = preview.guildDescription, !description.isEmpty {
                        Text(description).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 14) {
                        if let members = preview.memberCount {
                            Label(LocalizedString.string("invite.card.members", members.localized), systemImage: "person.2")
                        }
                        if let online = preview.presenceCount {
                            Label(LocalizedString.string("invite.card.online", online.localized), systemImage: "circle.fill")
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    if let inviter = preview.inviter {
                        Text(LocalizedString.string("sidebar.join.invitedBy", inviter.displayName)).font(.caption).foregroundStyle(.secondary)
                    }
                    if let expires = preview.expiresAt {
                        Text(LocalizedString.string("sidebar.join.expires", expires.localized(date: .abbreviated, time: .shortened)))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: LayoutMetrics.cardRadius, style: .continuous).fill(.primary.opacity(0.05)))
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(LocalizedString.string("server.create.open")) { model.presentCreateServer() }
                Spacer()
                Button(isJoining ? LocalizedString.string("invite.card.joining") : LocalizedString.string("sidebar.join.action")) { join() }
                    .buttonStyle(.mainAction)
                    .keyboardShortcut(.defaultAction)
                    .disabled(preview == nil || isJoining || isResolving)
            }
        }
        .padding(18)
        .frame(width: 420)
        .onChange(of: input) { _, _ in preview = nil; error = nil }
    }

    private var code: String? {
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if let url = URL(string: value), let host = url.host?.lowercased(),
           host == "discord.gg" || host == "discord.com" || host == "www.discord.com" {
            let parts = url.pathComponents.filter { $0 != "/" }
            if host == "discord.gg", let first = parts.first { return first }
            if parts.count >= 2, parts[0] == "invite" { return parts[1] }
            return nil
        }
        for prefix in ["discord.gg/", "www.discord.gg/", "discord.com/invite/", "www.discord.com/invite/"] {
            if value.lowercased().hasPrefix(prefix) {
                value = String(value.dropFirst(prefix.count))
                break
            }
        }
        if let end = value.firstIndex(where: { $0 == "?" || $0 == "/" }) {
            value = String(value[..<end])
        }
        return value.isEmpty ? nil : value
    }

    private func initials(_ name: String?) -> String {
        let words = (name ?? "?").split(separator: " ")
        return String(words.prefix(2).compactMap(\.first)).uppercased()
    }

    private func resolve() {
        guard let code, !isResolving else { return }
        isResolving = true
        error = nil
        Task {
            do {
                let value = try await model.service.invitePreview(code: code)
                preview = value
                isResolving = false
            } catch {
                self.error = ServiceErrorMessage.text(error)
                isResolving = false
            }
        }
    }

    private func join() {
        guard let code, !isJoining else { return }
        isJoining = true
        error = nil
        Task {
            let guild = await model.joinInvite(code)
            isJoining = false
            if let guild {
                await model.select(scope: .guild(guild.id))
                dismiss()
            } else {
                self.error = LocalizedString.string("sidebar.join.failed")
            }
        }
    }
}
