import SwiftUI

/// The guild's integrations. Discord does not let a client add one, so the sheet lists them
/// and allows removing one: each row names the integration, its type, the account it belongs
/// to and the state flags Discord reports.
struct IntegrationsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    @State private var loading = true
    @State private var retry = 0
    @State private var confirming: GuildIntegration?
    @State private var deleting: Snowflake?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("members.integrations.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("members.integrations.done")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Divider()
            if loading {
                ProgressView(LocalizedString.string("members.integrations.loading"))
                    .frame(maxWidth: .infinity, alignment: .center)
            } else if integrations.isEmpty {
                Text(model.integrationsError ?? LocalizedString.string("members.integrations.empty"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.integrationsError != nil {
                    Button(LocalizedString.string("members.integrations.tryAgain")) { retry += 1 }
                        .controlSize(.small)
                }
            } else {
                SheetScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(integrations) { row($0) }
                    }
                }
                .frame(height: 340)
                if let error = model.integrationsError {
                    HStack(spacing: 8) {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                        Button(LocalizedString.string("members.integrations.tryAgain")) { retry += 1 }
                            .controlSize(.small)
                    }
                }
            }
            HStack(alignment: .center, spacing: 12) {
                Text(LocalizedString.string("members.integrations.readOnly"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(LocalizedString.string("members.integrations.openAppDirectory"), systemImage: "safari") {
                    ExternalURLRouter.shared.open(ExternalHandoff.appDirectoryURL)
                }
                .controlSize(.small)
            }
        }
        .padding(16)
        .frame(width: 640)
        .task(id: retry) { await load() }
    }

    private var integrations: [GuildIntegration] {
        model.integrationsByGuild[guild] ?? []
    }

    private func row(_ integration: GuildIntegration) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "puzzlepiece.extension")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary))
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(integration.name.isEmpty
                         ? LocalizedString.string("members.integrations.type.unknown")
                         : integration.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    badge(integration.kindLabel)
                    ForEach(integration.badges, id: \.self) { badge($0) }
                }
                if let account = integration.account, !account.name.isEmpty {
                    Text(LocalizedString.string("members.integrations.account", account.name))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Button {
                confirming = integration
            } label: {
                if deleting == integration.id {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "trash")
                }
            }
            .buttonStyle(.borderless).handPointer()
            .controlSize(.small)
            .disabled(deleting != nil)
            .help(LocalizedString.string("members.integrations.remove"))
            .accessibilityLabel(LocalizedString.string("members.integrations.removeNamed", integration.name))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .confirmationDialog(
            LocalizedString.string("members.integrations.removeConfirm", integration.name),
            isPresented: Binding(get: { confirming?.id == integration.id },
                                 set: { if !$0 { confirming = nil } }),
            presenting: integration
        ) { value in
            Button(LocalizedString.string("members.integrations.removeAction"), role: .destructive) {
                Task { await remove(value) }
            }
            Button(LocalizedString.string("members.integrations.cancel"), role: .cancel) {}
        } message: { _ in
            Text(LocalizedString.string("members.integrations.removeMessage"))
        }
    }

    private func remove(_ integration: GuildIntegration) async {
        deleting = integration.id
        await model.deleteIntegration(integration.id, guild: guild)
        deleting = nil
        confirming = nil
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(.quaternary))
    }

    private func load() async {
        loading = true
        await model.loadIntegrations(guild: guild)
        if Task.isCancelled { return }
        loading = false
    }
}
