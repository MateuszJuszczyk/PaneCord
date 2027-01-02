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

/// The token is a credential, so it is masked until the user asks to see it. Then the whole
/// address is shown, which holds the token and is what other programs ask for.
struct WebhookTokenRow: View {
    var webhook: Webhook
    @State var isRevealed = false

    var body: some View {
        if let token = webhook.token, let url = webhook.url {
            let toggle = LocalizedString.string(isRevealed ? "sidebar.webhooks.hideToken" : "sidebar.webhooks.showToken")
            HStack(alignment: .top, spacing: 2) {
                Group {
                    if isRevealed {
                        Text(url.absoluteString).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(webhook.maskedToken ?? "").lineLimit(1).truncationMode(.middle)
                    }
                }
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(minHeight: 18)
                .padding(.trailing, 2)
                Button { isRevealed.toggle() } label: {
                    Image(systemName: isRevealed ? "eye.slash" : "eye").frame(width: 20, height: 18).contentShape(Rectangle())
                }
                .help(toggle)
                .accessibilityLabel(toggle)
                WebhookCopyButton(label: LocalizedString.string("sidebar.webhooks.copyToken"), value: token)
                    .labelStyle(.iconOnly)
                    .frame(width: 20, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .imageScale(.small)
        }
    }
}

/// Copies a value and says so for a moment.
struct WebhookCopyButton: View {
    var label: String
    var value: String
    var systemImage = "doc.on.doc"
    var pasteboard = NSPasteboard.general
    @State private var copies = 0
    @State private var showsCopied = false

    var body: some View {
        Button(label, systemImage: showsCopied ? "checkmark" : systemImage, action: copy)
            .help(label)
            .task(id: copies) {
                guard copies > 0 else { return }
                showsCopied = true
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { showsCopied = false }
            }
    }

    func copy() {
        pasteboard.clearContents()
        guard pasteboard.setString(value, forType: .string) else { return }
        copies += 1
        AccessibilityNotification.Announcement(LocalizedString.string("members.invites.copied")).post()
    }
}

/// A channel's webhooks: list, create and delete.
struct WebhooksView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var channel: Channel
    @State private var name = ""
    @State private var creating = false
    @State private var confirming: Webhook?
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
                SheetScrollView {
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
        .frame(width: 540)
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
                WebhookTokenRow(webhook: webhook)
                if let owner = webhook.owner {
                    Text(owner.displayName)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if let url = webhook.url {
                WebhookCopyButton(label: LocalizedString.string("sidebar.webhooks.copyURL"), value: url.absoluteString, systemImage: "link")
                    .controlSize(.small)
            }
            Button(role: .destructive) { confirming = webhook } label: {
                Image(systemName: "trash").foregroundStyle(.red).frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .controlSize(.small)
            .disabled(model.isLoadingWebhooks)
            .help(LocalizedString.string("sidebar.webhooks.delete"))
            .padding(.leading, 8)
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
        Task { await model.deleteWebhook(webhook.id, channel: channel.id) }
    }
}
