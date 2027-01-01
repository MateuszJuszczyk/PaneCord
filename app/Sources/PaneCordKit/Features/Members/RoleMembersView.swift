import SwiftUI

/// Every member holding one role, read from the guild member-search route with a role
/// filter. The list is fetched whole rather than paged in the sheet: a role rarely holds
/// more than a few hundred members and the sheet shows them in one scroll.
struct RoleMembersView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    var role: Role
    @State private var members: [Member] = []
    @State private var loading = true
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(role.color.map { Color(rgb: $0) } ?? Color.secondary)
                    .frame(width: 8, height: 8)
                Text(LocalizedString.string("members.roleMembers.title", role.name))
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Button(LocalizedString.string("members.roleMembers.done")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Divider()
            if loading {
                ProgressView(LocalizedString.string("members.roleMembers.loading"))
                    .frame(maxWidth: .infinity, alignment: .center)
            } else if members.isEmpty {
                Text(error ?? LocalizedString.string("members.roleMembers.empty"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if error != nil {
                    Button(LocalizedString.string("members.roleMembers.tryAgain")) { retry += 1 }
                        .controlSize(.small)
                }
            } else {
                Text(LocalizedString.string("members.roleMembers.count", members.count))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                SheetScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(members) { member in
                            row(member)
                        }
                    }
                }
                .frame(height: 300)
            }
        }
        .padding(16)
        .frame(width: 380)
        .task(id: retry) { await load() }
    }

    private func row(_ member: Member) -> some View {
        HStack(spacing: 8) {
            AvatarView(user: member.user, size: 22)
            Text(member.displayName)
                .font(.system(size: 12.5, weight: .medium))
                .lineLimit(1)
            if member.nickname != nil {
                Text(member.user.displayName)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if member.timeoutUntil != nil {
                Text(LocalizedString.string("members.roleMembers.timedOut"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        loading = true
        error = nil
        let found = await model.membersHolding(role: role.id, guild: guild)
        if Task.isCancelled { return }
        members = found
        if found.isEmpty, let message = model.memberLoadError { error = message }
        loading = false
    }
}
