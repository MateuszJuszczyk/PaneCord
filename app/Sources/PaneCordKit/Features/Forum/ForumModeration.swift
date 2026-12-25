import AppKit
import SwiftUI

/// What a moderator or a post's author can do to one forum post.
enum ForumPostAction: Equatable {
    case pin(Bool), lock(Bool), close(Bool), rename(String), delete, follow(Bool)
    case notifications(ThreadNotificationLevel), mute(Bool)
}

extension ForumModel {
    /// Runs one action and updates the loaded list on success, because the mock (and a
    /// gateway that is slow) will not echo it. Returns true when the service accepted it.
    @discardableResult
    func moderate(_ post: Channel, _ action: ForumPostAction, app: AppModel) async -> Bool {
        guard !moderating.contains(post.id), post.id != 0 else { return false }
        moderating.insert(post.id)
        defer { moderating.remove(post.id) }
        error = nil
        do {
            switch action {
            case .pin(let on):
                try await service.setThreadPinned(post.id, pinned: on)
                withListAnimation { list.setPinned(on, for: post.id) }
            case .lock(let on):
                guard await app.performThreadAction(.lock(on), thread: post, parent: parent.id, guild: parent.guildID) else { return false }
                var updated = post; updated.threadLocked = on
                withListAnimation { list.replace(updated) }
            case .close(let on):
                guard await app.performThreadAction(.archive(on), thread: post, parent: parent.id, guild: parent.guildID) else { return false }
                if on { withListAnimation { list.removePost(post.id) } }
            case .rename(let name):
                guard await app.performThreadAction(.rename(name), thread: post, parent: parent.id, guild: parent.guildID) else { return false }
                var updated = post; updated.name = name
                withListAnimation { list.replace(updated) }
            case .delete:
                try await service.deleteChannel(post.id)
                withListAnimation { list.removePost(post.id) }
            case .follow(let join):
                guard await app.performThreadAction(.membership(join), thread: post, parent: parent.id, guild: parent.guildID) else { return false }
                var updated = post; updated.isThreadMember = join
                withListAnimation { list.replace(updated) }
            case .notifications(let level):
                let flags = level.applied(to: threadFlags[post.id] ?? 0)
                threadFlags[post.id] = try await service.updateThreadNotifications(thread: post.id, flags: flags, muted: false, mute: nil) ?? flags
            case .mute(let on):
                _ = try await service.updateThreadNotifications(thread: post.id, flags: nil, muted: on, mute: nil)
            }
            return true
        } catch {
            if !Task.isCancelled { self.error = ServiceErrorMessage.text(error) }
            return false
        }
    }

    /// Posts reorder or vanish when pinned, closed or deleted; a short ease keeps the rows
    /// from jumping. Reduce Motion turns it off.
    private func withListAnimation(_ change: () -> Void) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { change() }
        else { withAnimation(.paneStandard, change) }
    }
}

extension AppModel {
    /// Lock, pin, close, rename and delete need Manage Threads; a post's own author may also
    /// rename and close it.
    func canModerateThreads(in guild: Snowflake) -> Bool { can(.manageThreads, in: guild) }
    func canEditPost(_ post: Channel) -> Bool {
        canModerateThreads(in: post.guildID) || (post.threadOwnerID != nil && post.threadOwnerID == currentUser?.id)
    }
}

/// The context menu of one forum post: only the actions the account may take.
struct ForumPostMenuItems: View {
    @Environment(AppModel.self) private var app
    let forum: ForumModel
    let post: Channel
    let isPinned: Bool
    let onRetag: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void

    var body: some View {
        let moderator = app.canModerateThreads(in: post.guildID)
        let editable = app.canEditPost(post)
        let busy = forum.moderating.contains(post.id)
        let retags = editable || forum.canRetagAnyPost
        Group {
            if moderator {
                Button(LocalizedString.string(isPinned ? "forum.post.unpin" : "forum.post.pin"), systemImage: isPinned ? "pin.slash" : "pin") { run(.pin(!isPinned)) }
                let locked = post.threadLocked == true
                Button(LocalizedString.string(locked ? "chat.threads.unlock" : "chat.threads.lock"), systemImage: locked ? "lock.open" : "lock") { run(.lock(!locked)) }
            }
            if editable {
                if let archived = post.threadArchived {
                    Button(LocalizedString.string(archived ? "forum.post.open" : "forum.post.close"), systemImage: archived ? "arrow.uturn.backward" : "archivebox") { run(.close(!archived)) }
                }
                Button(LocalizedString.string("chat.threads.rename"), systemImage: "pencil", action: onRename)
            }
            if retags {
                Button(LocalizedString.string("forum.tags.open"), systemImage: "tag", action: onRetag)
                    .disabled(forum.details == nil || forum.creating)
            }
            if moderator || retags { Divider() }
            Button(LocalizedString.string(post.isThreadMember ? "chat.threads.leave" : "chat.threads.join"),
                   systemImage: post.isThreadMember ? "bell.slash" : "bell") { run(.follow(!post.isThreadMember)) }
            if post.isThreadMember {
                Menu(LocalizedString.string("forum.post.notifications"), systemImage: "bell.badge") {
                    ForEach(ThreadNotificationLevel.allCases, id: \.self) { level in
                        Toggle(LocalizedString.string(level.titleKey), isOn: Binding(
                            get: { ThreadNotificationLevel(flags: forum.threadFlags[post.id] ?? 0) == level },
                            set: { _ in run(.notifications(level)) }))
                    }
                    Divider()
                    Button(LocalizedString.string("forum.post.mute")) { run(.mute(true)) }
                    Button(LocalizedString.string("forum.post.unmute")) { run(.mute(false)) }
                }
            }
            if moderator {
                Divider()
                Button(LocalizedString.string("forum.post.delete"), systemImage: "trash", role: .destructive, action: onDelete)
            }
        }
        .disabled(busy)
    }

    private func run(_ action: ForumPostAction) { Task { await forum.moderate(post, action, app: app) } }
}

extension ThreadNotificationLevel {
    var titleKey: String {
        switch self {
        case .allMessages: "forum.post.notify.all"
        case .onlyMentions: "forum.post.notify.mentions"
        case .nothing: "forum.post.notify.none"
        }
    }
}

/// Renames one post. The text field takes focus when the sheet opens.
struct ForumRenameSheet: View {
    let post: Channel
    let save: (String) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var saving = false
    @FocusState private var focused: Bool
    init(post: Channel, save: @escaping (String) async -> Bool) {
        self.post = post; self.save = save; _name = State(initialValue: post.name)
    }
    private var valid: Bool { (1...100).contains(name.unicodeScalars.count) }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(LocalizedString.string("forum.post.renameTitle")).font(.headline)
            TextField(LocalizedString.string("chat.threads.nameField"), text: $name)
                .textFieldStyle(.roundedBorder).focused($focused).onSubmit(commit)
            HStack {
                Button(LocalizedString.string("common.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(LocalizedString.string("chat.threads.saveName"), action: commit)
                    .keyboardShortcut(.defaultAction).disabled(!valid || saving)
            }
        }
        .padding(20).frame(width: 340)
        .onAppear { focused = true }
    }
    private func commit() {
        guard valid, !saving else { return }
        saving = true
        Task { if await save(name) { dismiss() } else { saving = false } }
    }
}
