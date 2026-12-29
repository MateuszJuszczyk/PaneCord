import SwiftUI

/// Create a blank server. Discord's own flow asks for a name and an icon and nothing else;
/// the channels arrive with the template the core sends.
struct CreateServerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var isCreating = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(LocalizedString.string("server.create.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("server.create.cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Text(LocalizedString.string("server.create.hint"))
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField(LocalizedString.string("server.create.namePlaceholder"), text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit { create() }
            if let error = model.templateError {
                Text(error).font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(isCreating ? LocalizedString.string("server.create.creating")
                                  : LocalizedString.string("server.create.submit")) { create() }
                    .buttonStyle(.mainAction)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isValid || isCreating)
            }
        }
        .padding(18)
        .frame(width: 420)
        .onAppear { model.templateError = nil }
    }

    /// Discord refuses a name shorter than two characters, so the button does too rather
    /// than letting the request fail.
    private var isValid: Bool {
        (2...100).contains(name.trimmingCharacters(in: .whitespacesAndNewlines).count)
    }

    private func create() {
        guard isValid, !isCreating else { return }
        isCreating = true
        Task {
            let guild = await model.createGuild(name: name)
            isCreating = false
            if guild != nil { dismiss() }
        }
    }
}
