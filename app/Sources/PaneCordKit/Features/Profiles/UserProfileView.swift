import AppKit
import SwiftUI

/// Owns its presentation locally so it also works in independently hosted message rows.
struct UserProfileButton: View {
    var user: User
    var member: Member? = nil
    var size: CGFloat
    var showsStatus = false
    var statusRing: Color = .clear
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            AvatarView(user: user, size: size, showsStatus: showsStatus, statusRing: statusRing)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show profile for \(member?.displayName ?? user.displayName)" + (member == nil ? "" : ", \(user.status.label)"))
        .help("Show profile")
        .popover(isPresented: $isPresented, arrowEdge: .trailing) {
            UserProfileView(user: user, member: member)
        }
        .onChange(of: user.id) { _, _ in isPresented = false }
    }
}

struct UserProfileView: View {
    var user: User
    var member: Member? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                AvatarView(user: user, size: 56, showsStatus: true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(member?.displayName ?? user.displayName)
                        .font(.headline)
                        .foregroundStyle(member?.colorRole?.color.map { Color(rgb: $0) } ?? .primary)
                        .textSelection(.enabled)
                    if member?.nickname != nil && member?.displayName != user.displayName {
                        Text(user.displayName).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Text("@\(user.username)").font(.subheadline).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    if user.isBot {
                        Text("APP").font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }

            if user.status != .unknown || !user.activities.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    if user.status != .unknown {
                        HStack(spacing: 6) {
                            StatusDot(status: user.status, size: 9)
                            Text(user.status.label)
                        }
                        .font(.callout)
                    }
                    ForEach(Array(user.activities.enumerated()), id: \.offset) { _, activity in
                        Text(activity).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if let member, !member.roles.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Roles").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(member.roles) { role in
                                HStack(spacing: 6) {
                                    Circle().fill(role.color.map { Color(rgb: $0) } ?? Color.secondary)
                                        .frame(width: 7, height: 7)
                                    Text(role.name).font(.callout)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 120)
                }
            }

            Divider()
            Button("Copy User ID", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(String(user.id), forType: .string)
            }
            .controlSize(.small)
        }
        .padding(16)
        .frame(width: 280, alignment: .leading)
    }
}
