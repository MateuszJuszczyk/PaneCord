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
            Text("New thread").font(.headline)
            Text("Start a discussion from this message.").foregroundStyle(.secondary)
            if let created {
                Label(created.name, systemImage: "number.square")
                HStack {
                    Button("Done") { dismiss() }
                    Spacer()
                    Button("Open thread") {
                        Task { await model.openThread(created, parent: message.channelID, guild: created.guildID) }
                        dismiss()
                    }.keyboardShortcut(.defaultAction)
                }
            } else {
                TextField("Thread name", text: $name).textFieldStyle(.roundedBorder)
                    .focused($focused).disabled(pending).onSubmit(create)
                    .accessibilityLabel("Thread name")
                if case .failed(let error) = model.threadCreations[message.id] {
                    Text(error).foregroundStyle(.secondary).textSelection(.enabled)
                    Text("Check the thread list before trying again; the request may have succeeded.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !model.canCreateThread(from: message) {
                    Text("This message is no longer available in the selected channel.").font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Cancel") { creationTask?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    if pending { ProgressView("Creating…").controlSize(.small) }
                    Button("Create thread", action: create).keyboardShortcut(.defaultAction)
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
