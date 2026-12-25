import SwiftUI

/// Every webhook in a guild, across all its channels. Unlike the per-channel sheet this
/// one can rename a webhook and move it to another channel, which is the only way to fix
/// a webhook that was created in the wrong place.
struct GuildWebhooksView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    @State private var editing: Webhook?
    @State private var confirming: Webhook?
    @State private var revealed: Set<Snowflake> = []

    private var webhooks: [Webhook] { model.guildWebhooksByGuild[guild] ?? [] }

    /// Text-like channels, which is where Discord accepts a webhook.
    private var targets: [Channel] {
        (model.channelsByGuild[guild] ?? []).filter {
            $0.kind == .text || $0.kind == .announcement || $0.kind.holdsPosts
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("sidebar.guildWebhooks.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("sidebar.guildWebhooks.done")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Divider()
            if model.isLoadingWebhooks && webhooks.isEmpty {
                ProgressView(LocalizedString.string("sidebar.guildWebhooks.loading"))
                    .frame(maxWidth: .infinity, alignment: .center)
            } else if webhooks.isEmpty {
                Text(LocalizedString.string("sidebar.guildWebhooks.empty"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(webhooks) { webhook in
                            row(webhook)
                        }
                    }
                }
                .frame(height: 300)
            }
            if let message = model.webhookError {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 520)
        .task { await model.loadGuildWebhooks(guild: guild) }
        .sheet(item: $editing) { webhook in
            GuildWebhookEditView(guild: guild, webhook: webhook, targets: targets)
        }
        .confirmationDialog(
            confirming.map { webhook in
                webhook.name.isEmpty
                    ? LocalizedString.string("sidebar.guildWebhooks.deleteTitleFallback")
                    : LocalizedString.string("sidebar.guildWebhooks.deleteTitle", webhook.name)
            } ?? LocalizedString.string("sidebar.guildWebhooks.deleteTitleFallback"),
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible
        ) {
            if let webhook = confirming {
                Button(LocalizedString.string("sidebar.guildWebhooks.delete"), role: .destructive) {
                    delete(webhook)
                }
            }
            Button(LocalizedString.string("sidebar.guildWebhooks.cancel"), role: .cancel) { confirming = nil }
        } message: {
            Text(LocalizedString.string("sidebar.guildWebhooks.deleteDetail"))
        }
    }

    private func row(_ webhook: Webhook) -> some View {
        HStack(spacing: 8) {
            avatar(webhook)
            VStack(alignment: .leading, spacing: 1) {
                Text(webhook.name.isEmpty
                     ? LocalizedString.string("sidebar.guildWebhooks.unnamed")
                     : webhook.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                Text(channelName(webhook.channelID))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let token = webhook.token, !token.isEmpty {
                    HStack(spacing: 4) {
                        Text(revealed.contains(webhook.id) ? token : (webhook.maskedToken ?? ""))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button {
                            if revealed.contains(webhook.id) { revealed.remove(webhook.id) }
                            else { revealed.insert(webhook.id) }
                        } label: {
                            Image(systemName: revealed.contains(webhook.id) ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.plain)
                        .controlSize(.mini)
                        .help(LocalizedString.string(revealed.contains(webhook.id)
                                                     ? "sidebar.guildWebhooks.hideToken"
                                                     : "sidebar.guildWebhooks.showToken"))
                    }
                }
            }
            Spacer(minLength: 0)
            Button {
                editing = webhook
            } label: {
                Image(systemName: "pencil")
            }
            .buttonStyle(.plain)
            .controlSize(.small)
            .disabled(model.isLoadingWebhooks)
            .help(LocalizedString.string("sidebar.guildWebhooks.edit"))
            Button(role: .destructive) { confirming = webhook } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.plain)
            .controlSize(.small)
            .disabled(model.isLoadingWebhooks)
            .help(LocalizedString.string("sidebar.guildWebhooks.delete"))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func avatar(_ webhook: Webhook) -> some View {
        Group {
            if let url = webhook.avatarURL {
                RemoteImage(request: MediaRequest(url: url, maxPixel: 64, animated: false),
                            fill: false, placeholder: .clear)
            } else {
                Image(systemName: "link").font(.system(size: 14, weight: .light)).foregroundStyle(.secondary)
            }
        }
        .frame(width: 28, height: 28)
    }

    /// The channel's name, or a placeholder when the guild's channel list has not loaded
    /// the one the webhook posts into.
    private func channelName(_ channel: Snowflake) -> String {
        guard let match = targets.first(where: { $0.id == channel }) else {
            return LocalizedString.string("sidebar.guildWebhooks.unknownChannel")
        }
        return "#\(match.name)"
    }

    private func delete(_ webhook: Webhook) {
        confirming = nil
        revealed.remove(webhook.id)
        Task {
            await model.deleteWebhook(webhook.id, channel: webhook.channelID)
            await model.loadGuildWebhooks(guild: guild)
        }
    }
}

/// Rename one webhook and pick the channel it posts into. Both fields start at the
/// webhook's current values, so saving without a change is a no-op the core accepts.
struct GuildWebhookEditView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    var webhook: Webhook
    var targets: [Channel]
    @State private var name: String
    @State private var channel: Snowflake
    @State private var saving = false
    @State private var draftError: String?

    init(guild: Snowflake, webhook: Webhook, targets: [Channel]) {
        self.guild = guild
        self.webhook = webhook
        self.targets = targets
        _name = State(initialValue: webhook.name)
        _channel = State(initialValue: webhook.channelID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(LocalizedString.string("sidebar.guildWebhooks.editTitle")).font(.headline)
            Divider()
            TextField(LocalizedString.string("sidebar.guildWebhooks.nameField"), text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit { save() }
            Picker(LocalizedString.string("sidebar.guildWebhooks.channelField"), selection: $channel) {
                ForEach(targets) { target in
                    Text("#\(target.name)").tag(target.id)
                }
            }
            .pickerStyle(.menu)
            .controlSize(.small)
            if let message = draftError ?? model.webhookError {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(LocalizedString.string("sidebar.guildWebhooks.cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(saving
                       ? LocalizedString.string("sidebar.guildWebhooks.saving")
                       : LocalizedString.string("sidebar.guildWebhooks.save")) { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || model.isLoadingWebhooks || trimmedName.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 380)
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func save() {
        let name = trimmedName
        do {
            try WebhookDraft.validate(name: name)
        } catch let failure as WebhookDraft.Failure {
            draftError = failure.message
            return
        } catch {
            draftError = ServiceErrorMessage.text(error)
            return
        }
        draftError = nil
        saving = true
        Task {
            await model.modifyWebhook(webhook.id, guild: guild,
                                      name: name == webhook.name ? nil : name,
                                      channel: channel == webhook.channelID ? nil : channel,
                                      avatar: nil)
            saving = false
            if model.webhookError == nil { dismiss() }
        }
    }
}
