import SwiftUI
import AppKit

struct FriendsView: View {
    @Environment(AppModel.self) private var model
    @State private var filter: Filter = .friends
    @State private var addID = ""
    @State private var confirmation: Confirmation?
    struct Confirmation: Identifiable { let id: Snowflake; let action: FriendAction; let label: String; let kind: UInt64? }

    enum Filter: String, CaseIterable, Identifiable {
        case friends = "Friends", incoming = "Incoming", outgoing = "Outgoing", blocked = "Blocked", unknown = "Other"
        var id: String { rawValue }
        func includes(_ kind: UInt64?) -> Bool {
            switch self {
            case .friends: kind == 1
            case .incoming: kind == 3
            case .outgoing: kind == 4
            case .blocked: kind == 2
            case .unknown: kind == nil || ![1, 2, 3, 4].contains(kind!)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Friends").font(.title2.weight(.semibold))
            HStack {
                TextField("User ID", text: $addID).textFieldStyle(.roundedBorder)
                Button("Add Friend") {
                    guard let id = UInt64(addID), id > 0 else { return }
                    Task { await model.performFriendAction(.add, user: id) }
                }.disabled(UInt64(addID) == nil || UInt64(addID) == 0)
            }
            if let id = UInt64(addID), let status = model.friendActions[id] { statusText(status) }
            if let notice = model.friendActionNotice { Text(notice).font(.callout).foregroundStyle(.secondary) }
            Picker("Relationship filter", selection: $filter) {
                ForEach(Filter.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }.pickerStyle(.segmented)
            let entries = model.friends.filter { filter.includes($0.kind) }
            if model.friendsLoading && model.friends.isEmpty {
                ProgressView("Loading friends…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if entries.isEmpty {
                ContentUnavailableView("No \(filter.rawValue.lowercased())", systemImage: "person.2", description: Text("There are no relationships in this list."))
            } else {
                List(entries) { entry in
                    HStack(spacing: 12) {
                        if let user = entry.user {
                            UserProfileButton(user: user, size: 36, showsStatus: user.status != .unknown,
                                              loadProfile: { await model.loadProfile(user: user.id) })
                            VStack(alignment: .leading) {
                                Text(entry.nickname ?? user.displayName).fontWeight(.medium)
                                if user.status != .unknown { Text(user.status.label).font(.caption).foregroundStyle(.secondary) }
                            }
                        } else {
                            Image(systemName: "person.crop.circle").font(.system(size: 32)).foregroundStyle(.secondary)
                            VStack(alignment: .leading) {
                                Text(entry.nickname ?? "User \(entry.id)")
                                if entry.nickname != nil { Text("User \(entry.id)").font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                        Spacer()
                        if let status = model.friendActions[entry.id] { statusText(status) }
                        Group {
                        if entry.kind == 1 { Button("Message") { Task { await model.messageFriend(entry.id) } } }
                        if entry.kind == 3 { Button("Accept") { Task { await model.performFriendAction(.accept, user: entry.id) } } }
                        if let kind = entry.kind, [1, 2, 3, 4].contains(kind) {
                            let label = kind == 1 ? "Remove Friend" : kind == 2 ? "Unblock" : kind == 3 ? "Reject" : "Cancel Request"
                            Button(label) { confirmation = Confirmation(id: entry.id, action: .remove, label: label, kind: entry.kind) }
                            if kind != 2 { Button("Block") { confirmation = Confirmation(id: entry.id, action: .block, label: "Block", kind: entry.kind) } }
                        }
                        }.disabled(model.friendActions[entry.id] == .pending || model.friendActions[entry.id] == .waiting)
                        Button("Copy ID") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(String(entry.id), forType: .string) }
                    }
                    .padding(.vertical, 4)
                }.listStyle(.plain)
            }
        }
        .confirmationDialog(confirmation?.label ?? "Confirm", isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }), presenting: confirmation) { item in
            Button(item.label, role: .destructive) { Task { await model.performFriendAction(item.action, user: item.id, expectedKind: item.kind) } }
        } message: { item in Text("\(item.label) user \(item.id)?") }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    @ViewBuilder private func statusText(_ status: AppModel.FriendActionStatus) -> some View {
        switch status {
        case .pending: ProgressView().controlSize(.small)
        case .waiting: Text("Waiting for confirmation…").font(.caption).foregroundStyle(.secondary)
        case .failed(let message): Text(message).font(.caption).foregroundStyle(.secondary)
        }
    }
}
