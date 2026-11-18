import SwiftUI

/// The form a slash command with required options opens. One field per required option.
struct SlashCommandFormView: View {
    let form: SlashCommandForm
    /// Returns an error message, or nil when the command was sent.
    let submit: @MainActor ([CommandOptionValue]) async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var pending = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("/\(form.command.name)").font(.title2.bold())
            if !form.command.description.isEmpty {
                Text(form.command.description).font(.callout).foregroundStyle(.secondary)
            }
            ForEach(form.fields) { field in
                fieldView(field)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Send") {
                    pending = true
                    error = nil
                    let values = form.values()
                    Task {
                        let failure = await submit(values)
                        pending = false
                        if let failure { error = failure } else { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!form.canSend || pending)
            }
        }
        .padding(24)
        .frame(width: 420)
        .disabled(pending)
    }

    @ViewBuilder private func fieldView(_ field: SlashCommandForm.Field) -> some View {
        switch field.control {
        case .toggle:
            Toggle(field.option.name, isOn: Binding(get: { field.flag },
                                                    set: { form.setFlag($0, for: field.id) }))
        case .picker:
            Picker(field.option.name, selection: Binding(get: { field.selection },
                                                         set: { form.setSelection($0, for: field.id) })) {
                ForEach(field.option.choices) { choice in
                    Text(choice.name).tag(choice.value)
                }
            }
        case .text:
            VStack(alignment: .leading, spacing: 2) {
                TextField(field.option.name, text: Binding(get: { field.text },
                                                           set: { form.setText($0, for: field.id) }))
                if !field.option.description.isEmpty {
                    Text(field.option.description).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
