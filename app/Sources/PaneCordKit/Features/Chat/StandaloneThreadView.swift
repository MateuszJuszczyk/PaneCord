import SwiftUI

struct StandaloneThreadView: View {
    let parent: Channel
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var privateThread = false
    @State private var invitable = true
    @State private var pending = false
    @State private var created: Channel?
    @State private var error: String?
    @State private var task: Task<Void, Never>?
    private var valid: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.unicodeScalars.count <= 100 }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(LocalizedString.string("chat.thread.new")).font(.headline)
            if let created {
                Text(LocalizedString.string("chat.thread.created")).foregroundStyle(.secondary)
                Button(LocalizedString.string("chat.thread.open")) {
                    Task { await model.openThread(created, parent: parent.id, guild: parent.guildID) }
                    dismiss()
                }
                Button(LocalizedString.string("common.done")) { dismiss() }
            } else {
                TextField(LocalizedString.string("chat.threads.nameField"), text: $name).textFieldStyle(.roundedBorder)
                Toggle(LocalizedString.string("chat.threads.private"), isOn: $privateThread)
                if privateThread { Toggle(LocalizedString.string("chat.threads.invitable"), isOn: $invitable) }
                if let error {
                    Text(error).foregroundStyle(.secondary).textSelection(.enabled)
                    Text(LocalizedString.string("chat.thread.refreshList")).font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button(LocalizedString.string("common.cancel")) { task?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    if pending { ProgressView(LocalizedString.string("chat.thread.creating")).controlSize(.small) }
                    Button(LocalizedString.string("chat.thread.create"), action: create).keyboardShortcut(.defaultAction).disabled(!valid || pending)
                }
            }
        }.padding(24).frame(width: 400)
        .interactiveDismissDisabled(pending)
        .onDisappear { task?.cancel() }
    }
    private func create() {
        guard !pending, valid, model.selectedChannelID == parent.id, model.scope == .guild(parent.guildID),
              let admin = model.service as? any ThreadAdministrationService else { return }
        pending = true; error = nil
        let requestedName = name, requestedPrivate = privateThread, requestedInvitable = invitable
        let intent = model.navigationIntent
        task = Task {
            defer { pending = false }
            do {
                let result = try await admin.createStandaloneThread(parent: parent, name: requestedName, privateThread: requestedPrivate, invitable: requestedInvitable)
                try Task.checkCancellation()
                guard model.navigationIntent == intent, model.selectedChannelID == parent.id, model.scope == .guild(parent.guildID) else { return }
                guard result.parentID == parent.id, result.guildID == parent.guildID, result.threadKind == (requestedPrivate ? .private : .public) else { throw DiscordServiceError.unknownChannel }
                created = result
            } catch {
                guard !Task.isCancelled, model.navigationIntent == intent, model.selectedChannelID == parent.id else { return }
                self.error = ServiceErrorMessage.text(error)
            }
        }
    }
}
