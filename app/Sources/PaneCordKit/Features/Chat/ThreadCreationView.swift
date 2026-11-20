import SwiftUI

/// Explicit creation from a currently loaded message; no implicit join/navigation.
struct ThreadCreationView: View {
    let message: Message
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var creationTask: Task<Void, Never>?
    @FocusState private var focused: Bool
    private var pending: Bool { model.threadCreations[message.id] == .pending }
    private var created: Channel? {
        if case .created(let thread) = model.threadCreations[message.id] { return thread }
        return nil
    }
    private var valid: Bool { (1...100).contains(name.unicodeScalars.count) && model.canCreateThread(from: message) }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(LocalizedString.string("chat.thread.new")).font(.headline)
            Text(LocalizedString.string("chat.thread.newHint")).foregroundStyle(.secondary)
            if let created {
                Label(created.name, systemImage: "number.square")
                HStack {
                    Button(LocalizedString.string("common.done")) { dismiss() }
                    Spacer()
                    Button(LocalizedString.string("chat.thread.open")) {
                        Task { await model.openThread(created, parent: message.channelID, guild: created.guildID) }
                        dismiss()
                    }.keyboardShortcut(.defaultAction)
                }
            } else {
                TextField(LocalizedString.string("chat.threads.nameField"), text: $name).textFieldStyle(.roundedBorder)
                    .focused($focused).disabled(pending).onSubmit(create)
                    .accessibilityLabel(LocalizedString.string("chat.threads.nameField"))
                if case .failed(let error) = model.threadCreations[message.id] {
                    Text(error).foregroundStyle(.secondary).textSelection(.enabled)
                    Text(LocalizedString.string("chat.thread.checkList"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !model.canCreateThread(from: message) {
                    Text(LocalizedString.string("chat.thread.messageGone")).font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button(LocalizedString.string("common.cancel")) { creationTask?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    if pending { ProgressView(LocalizedString.string("chat.thread.creating")).controlSize(.small) }
                    Button(LocalizedString.string("chat.thread.create"), action: create).keyboardShortcut(.defaultAction)
                        .disabled(!valid || pending)
                }
            }
        }
        .padding(24).frame(width: 420)
        .onAppear { focused = true }
        .onDisappear { creationTask?.cancel() }
    }
    private func create() {
        guard valid, !pending, created == nil, creationTask == nil else { return }
        let requestedName = name
        creationTask = Task {
            _ = await model.createThread(from: message, name: requestedName)
            creationTask = nil
        }
    }
}
