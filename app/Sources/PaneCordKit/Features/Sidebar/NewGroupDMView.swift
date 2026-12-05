import SwiftUI

/// Creates a group DM from known friends. Discord supports up to nine recipients.
struct NewGroupDMView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<Snowflake> = []
    @State private var query = ""
    @State private var creating = false
    @State private var error: String?

    private var friends: [User] {
        model.friends
            .filter { $0.kind == 1 }
            .compactMap(\.user)
            .filter { !$0.isBot }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    private var filtered: [User] {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return friends }
        return friends.filter {
            $0.displayName.localizedCaseInsensitiveContains(value) || $0.username.localizedCaseInsensitiveContains(value)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(LocalizedString.string("sidebar.groupDm.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("common.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            TextField(LocalizedString.string("sidebar.groupDm.searchFriends"), text: $query)
                .textFieldStyle(.roundedBorder)
            if friends.isEmpty {
                ContentUnavailableView(LocalizedString.string("sidebar.groupDm.noFriendsTitle"), systemImage: "person.2",
                                       description: Text(LocalizedString.string("sidebar.groupDm.noFriends")))
                    .frame(minHeight: 160)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(filtered) { user in
                            Button {
                                if selected.contains(user.id) { selected.remove(user.id) } else { selected.insert(user.id) }
                            } label: {
                                HStack(spacing: 10) {
                                    AvatarView(user: user, size: 26, showsStatus: true)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(user.displayName).font(.callout)
                                        Text("@\(user.username)").font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                    Image(systemName: selected.contains(user.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selected.contains(user.id) ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 300)
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Text(selected.count < 2 ? "Select at least 2 friends" : "\(selected.count) selected")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(creating ? "Creating…" : "Create Group") { create() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected.count < 2 || selected.count > 9 || creating)
            }
        }
        .padding(18)
        .frame(width: 380)
        .task { await model.refreshFriends() }
    }

    private func create() {
        guard selected.count >= 2, selected.count <= 9, !creating else { return }
        creating = true
        error = nil
        Task {
            let channel = await model.createGroupDM(recipients: Array(selected))
            creating = false
            if channel != nil {
                dismiss()
            } else {
                self.error = "Could not create the group. Try again."
            }
        }
    }
}
