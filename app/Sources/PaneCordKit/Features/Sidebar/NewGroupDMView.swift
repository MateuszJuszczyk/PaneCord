import SwiftUI

/// The New Message picker: choose one person for a DM or several for a group DM (up to nine).
struct NewGroupDMView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<Snowflake> = []
    @State private var query = ""
    @State private var creating = false
    @State private var error: String?

    private var friends: [User] { model.newMessageCandidates }
    private var filtered: [User] { AppModel.filterCandidates(friends, query: query) }
    private var action: AppModel.NewMessageAction { .init(selected: selected.count) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(LocalizedString.string("sidebar.newMessage.title")).font(.headline)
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
                SheetScrollView(margin: 18) {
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
                            .buttonStyle(.plainHand)
                        }
                    }
                }
                .frame(maxHeight: 300)
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Text(hint).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(creating ? LocalizedString.string("sidebar.newMessage.creating")
                       : LocalizedString.string(action == .group ? "sidebar.newMessage.createGroup" : "sidebar.newMessage.message")) { create() }
                    .buttonStyle(.mainAction)
                    .keyboardShortcut(.defaultAction)
                    .disabled(action == .none || action == .tooMany || creating)
            }
        }
        .padding(18)
        .frame(width: 380)
        .task { await model.refreshFriends() }
    }

    private var hint: String {
        switch action {
        case .none: LocalizedString.string("sidebar.newMessage.hintNone")
        case .direct: LocalizedString.string("sidebar.newMessage.hintDirect")
        case .group: LocalizedString.string("sidebar.newMessage.hintGroup", selected.count)
        case .tooMany: LocalizedString.string("sidebar.newMessage.hintTooMany", AppModel.maximumGroupRecipients)
        }
    }

    private func create() {
        guard action == .direct || action == .group, !creating else { return }
        creating = true
        error = nil
        Task {
            let done = await model.startConversation(with: Array(selected))
            creating = false
            if done {
                dismiss()
            } else {
                self.error = LocalizedString.string("sidebar.newMessage.failed")
            }
        }
    }
}
