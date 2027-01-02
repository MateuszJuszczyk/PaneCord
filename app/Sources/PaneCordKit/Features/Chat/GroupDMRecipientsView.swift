import SwiftUI

/// Wraps a channel id so it can drive a `sheet(item:)`.
struct GroupDMRecipientsTarget: Identifiable, Hashable {
    let id: Snowflake
}

/// The recipients of one group DM: who is in it, who can still be added, and the group's
/// name. Every mutation folds the refreshed projection back into the cached channel, so the
/// header updates without a refetch.
struct GroupDMRecipientsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var channel: Snowflake
    @State private var name = ""
    @State private var pending: Snowflake?
    @State private var renaming = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("chat.recipients.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("chat.recipients.done")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Divider()
            nameField
            Divider()
            recipientsList
            Divider()
            addSection
            if let error {
                Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(width: 420)
        .onAppear { name = model.privateChannels.first { $0.id == channel }?.name ?? "" }
    }

    private var recipients: [User] { model.groupDMRecipients(channel) }
    private var addable: [User] { model.addableGroupRecipients(channel) }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(LocalizedString.string("chat.recipients.nameSection")).font(.subheadline.weight(.semibold))
            HStack(spacing: 8) {
                TextField(LocalizedString.string("chat.recipients.nameField"), text: $name)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { rename() }
                Button(renaming
                       ? LocalizedString.string("chat.recipients.saving")
                       : LocalizedString.string("chat.recipients.save")) { rename() }
                    .controlSize(.small)
                    .disabled(renaming || name == (model.privateChannels.first { $0.id == channel }?.name ?? ""))
            }
        }
    }

    private var recipientsList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(LocalizedString.string("chat.recipients.membersSection", recipients.count))
                .font(.subheadline.weight(.semibold))
            if recipients.isEmpty {
                Text(LocalizedString.string("chat.recipients.empty"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                SheetScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(recipients) { user in
                            row(user)
                        }
                    }
                }
                .frame(height: 200)
            }
        }
    }

    private func row(_ user: User) -> some View {
        HStack(spacing: 8) {
            AvatarView(user: user, size: 24)
            VStack(alignment: .leading, spacing: 0) {
                Text(user.displayName).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                Text("@" + user.username).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button {
                remove(user)
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.plainHand)
            .controlSize(.small)
            .disabled(pending != nil)
            .help(LocalizedString.string("chat.recipients.removeHelp", user.displayName))
            .accessibilityLabel(LocalizedString.string("chat.recipients.removeLabel", user.displayName))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var addSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(LocalizedString.string("chat.recipients.addSection")).font(.subheadline.weight(.semibold))
            if !model.canAddGroupRecipient(channel) {
                Text(LocalizedString.string("chat.recipients.full"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if addable.isEmpty {
                Text(LocalizedString.string("chat.recipients.noCandidates"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Menu(LocalizedString.string("chat.recipients.add")) {
                    ForEach(addable) { user in
                        Button(user.displayName) { add(user) }
                    }
                }
                .controlSize(.small)
                .disabled(pending != nil)
                .frame(maxWidth: 220, alignment: .leading)
            }
        }
    }

    private func add(_ user: User) {
        guard pending == nil else { return }
        pending = user.id
        error = nil
        Task {
            let ok = await model.addGroupRecipient(channel, user: user.id)
            if !Task.isCancelled, !ok { error = model.loadError }
            pending = nil
        }
    }

    private func remove(_ user: User) {
        guard pending == nil else { return }
        pending = user.id
        error = nil
        Task {
            let ok = await model.removeGroupRecipient(channel, user: user.id)
            if !Task.isCancelled, !ok { error = model.loadError }
            pending = nil
        }
    }

    private func rename() {
        guard !renaming else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        renaming = true
        error = nil
        Task {
            let ok = await model.editGroupDM(channel, name: trimmed.isEmpty ? nil : trimmed,
                                             clearName: trimmed.isEmpty)
            if !Task.isCancelled, !ok { error = model.loadError }
            renaming = false
        }
    }
}
