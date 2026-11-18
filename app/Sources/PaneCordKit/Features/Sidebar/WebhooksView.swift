import SwiftUI

/// The field rules Discord enforces on a webhook name, checked before any call.
enum WebhookDraft {
    static let maxNameLength = 80

    enum Failure: Error, Equatable {
        case nameEmpty
        case nameTooLong

        var message: String {
            switch self {
            case .nameEmpty: LocalizedString.string("sidebar.webhooks.nameEmpty")
            case .nameTooLong: LocalizedString.string("sidebar.webhooks.nameTooLong")
            }
        }
    }

    static func validate(name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Failure.nameEmpty }
        guard name.count <= maxNameLength else { throw Failure.nameTooLong }
    }
}

/// A channel's webhooks: list, create and delete. The token is a credential, so a row
/// shows it masked until the user asks to reveal it.
struct WebhooksView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var channel: Channel
    @State private var name = ""
    @State private var creating = false
    @State private var confirming: Webhook?
    @State private var revealed: Set<Snowflake> = []
    @State private var draftError: String?

    private var webhooks: [Webhook] { model.webhooksByChannel[channel.id] ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("sidebar.webhooks.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("sidebar.webhooks.done")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Divider()
            HStack(spacing: 8) {
                TextField(LocalizedString.string("sidebar.webhooks.nameField"), text: $name)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { create() }
                Button(creating
                       ? LocalizedString.string("sidebar.webhooks.creating")
                       : LocalizedString.string("sidebar.webhooks.create"), systemImage: "plus") { create() }
                    .controlSize(.small)
                    .disabled(creating || model.isLoadingWebhooks || trimmedName.isEmpty)
            }
            if model.isLoadingWebhooks && webhooks.isEmpty {
                ProgressView(LocalizedString.string("sidebar.webhooks.loading"))
                    .frame(maxWidth: .infinity, alignment: .center)
            } else if webhooks.isEmpty {
                Text(LocalizedString.string("sidebar.webhooks.empty"))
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
                .frame(height: 260)
            }
            if let message = draftError ?? model.webhookError {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 460)
        .task { await model.loadWebhooks(channel: channel.id) }
        .confirmationDialog(
            confirming.map { webhook in
                webhook.name.isEmpty
                    ? LocalizedString.string("sidebar.webhooks.deleteTitleFallback")
                    : LocalizedString.string("sidebar.webhooks.deleteTitle", webhook.name)
            } ?? LocalizedString.string("sidebar.webhooks.deleteTitleFallback"),
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible
        ) {
            if let webhook = confirming {
                Button(LocalizedString.string("sidebar.webhooks.delete"), role: .destructive) { delete(webhook) }
            }
            Button(LocalizedString.string("sidebar.webhooks.cancel"), role: .cancel) { confirming = nil }
        } message: {
            Text(LocalizedString.string("sidebar.webhooks.deleteDetail"))
        }
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func row(_ webhook: Webhook) -> some View {
        HStack(spacing: 8) {
            avatar(webhook)
            VStack(alignment: .leading, spacing: 1) {
                Text(webhook.name.isEmpty ? LocalizedString.string("sidebar.webhooks.unnamed") : webhook.name)
                    .font(.system(size: 12.5, weight: .medium))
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
                                                     ? "sidebar.webhooks.hideToken"
                                                     : "sidebar.webhooks.showToken"))
                    }
                }
                if let owner = webhook.owner {
                    Text(owner.displayName)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Button(role: .destructive) { confirming = webhook } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.plain)
            .controlSize(.small)
            .disabled(model.isLoadingWebhooks)
            .help(LocalizedString.string("sidebar.webhooks.delete"))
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

    private func create() {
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
        creating = true
        Task {
            await model.createWebhook(channel: channel.id, name: name, avatar: nil)
            creating = false
            if model.webhookError == nil { self.name = "" }
        }
    }

    private func delete(_ webhook: Webhook) {
        confirming = nil
        revealed.remove(webhook.id)
        Task { await model.deleteWebhook(webhook.id, channel: channel.id) }
    }
}
