import SwiftUI
import AppKit

struct FriendsView: View {
    @Environment(AppModel.self) private var model
    @State private var filter: Filter = .friends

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
                            UserProfileButton(user: user, size: 36, showsStatus: user.status != .unknown)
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
                        Button("Copy ID") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(String(entry.id), forType: .string) }
                    }
                    .padding(.vertical, 4)
                }.listStyle(.plain)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
