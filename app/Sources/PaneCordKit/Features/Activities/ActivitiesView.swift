import SwiftUI

/// The applications the client can launch as an embedded activity. Picking one creates
/// the invite that opens it in the current channel.
struct ActivitiesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var channel: Snowflake
    @State private var retry = 0
    @State private var launching: Snowflake?
    @State private var invite: ActivityInvite?
    @State private var inviteRequest: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("activities.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("activities.done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if model.isLoadingActivities && model.embeddedApplications.isEmpty {
                ProgressView(LocalizedString.string("activities.loading"))
                    .frame(maxWidth: .infinity, alignment: .center)
            } else if model.embeddedApplications.isEmpty {
                Text(model.activityError ?? LocalizedString.string("activities.empty"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.activityError != nil {
                    Button(LocalizedString.string("activities.tryAgain")) { retry += 1 }.controlSize(.small)
                }
            } else {
                SheetScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(model.embeddedApplications) { application in
                            row(application)
                        }
                    }
                }
                .frame(height: 320)
                if let error = model.activityError {
                    HStack(spacing: 8) {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                        Button(LocalizedString.string("activities.tryAgain")) { retry += 1 }.controlSize(.small)
                    }
                }
            }
            if let invite {
                Divider()
                inviteLine(invite)
            }
        }
        .padding(16)
        .frame(width: 460)
        .onDisappear { inviteRequest?.cancel() }
        .task(id: retry) { await model.loadEmbeddedApplications(guild: model.guild(owningChannel: channel), force: retry > 0) }
    }

    private func row(_ application: EmbeddedApplication) -> some View {
        HStack(spacing: 8) {
            icon(application)
            VStack(alignment: .leading, spacing: 1) {
                Text(application.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                if !application.subtitle.isEmpty {
                    Text(application.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            Button(launching == application.id
                   ? LocalizedString.string("activities.launching")
                   : LocalizedString.string("activities.launch")) {
                launch(application)
            }
            .controlSize(.small)
            .disabled(launching != nil)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func icon(_ application: EmbeddedApplication) -> some View {
        if let url = application.iconURL {
            AsyncImage(url: url) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                RoundedRectangle(cornerRadius: 6).fill(.quaternary)
            }
            .frame(width: 28, height: 28)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        } else {
            RoundedRectangle(cornerRadius: 6)
                .fill(.quaternary)
                .frame(width: 28, height: 28)
                .overlay {
                    Image(systemName: "app.dashed")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
        }
    }

    private func inviteLine(_ invite: ActivityInvite) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(LocalizedString.string("activities.inviteReady")).font(.subheadline.weight(.semibold))
            HStack(spacing: 8) {
                Text(invite.code)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let url = ExternalHandoff.activityURL(code: invite.code) {
                    Button(LocalizedString.string("activities.openInDiscord"), systemImage: "safari") {
                        ExternalURLRouter.shared.open(url)
                    }
                    .controlSize(.small)
                    Button(LocalizedString.string("activities.copyLink")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString((invite.url ?? url).absoluteString, forType: .string)
                    }
                    .controlSize(.small)
                }
            }
            Text(LocalizedString.string("activities.inviteHint"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func launch(_ application: EmbeddedApplication) {
        guard launching == nil else { return }
        launching = application.id
        invite = nil
        inviteRequest = Task {
            let created = await model.launchActivity(application.id, channel: channel)
            if !Task.isCancelled { invite = created }
            launching = nil
        }
    }
}
