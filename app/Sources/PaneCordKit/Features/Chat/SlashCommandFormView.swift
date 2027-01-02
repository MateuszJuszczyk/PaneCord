import SwiftUI

/// The form a slash command with required options opens. One field per required option.
struct SlashCommandFormView: View {
    let form: SlashCommandForm
    /// Returns an error message, or nil when the command was sent.
    let submit: @MainActor ([CommandOptionValue]) async -> String?
    /// Fetches autocomplete suggestions for one focused option and its current text.
    let suggest: @MainActor (String, String) async -> [CommandChoice]
    @Environment(\.dismiss) private var dismiss
    @State private var pending = false
    @State private var error: String?
    @State private var suggestions: [CommandChoice] = []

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
                Button(LocalizedString.string("common.cancel")) { dismiss() }
                Button(LocalizedString.string("common.send")) {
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
        case .autocomplete:
            autocompleteField(field)
        }
    }

    /// A text field whose suggestions come from the application. The list is fetched on a
    /// short debounce so typing does not issue one request per keystroke, and a failed fetch
    /// leaves the field usable with whatever the user typed.
    @ViewBuilder private func autocompleteField(_ field: SlashCommandForm.Field) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            TextField(field.option.name, text: Binding(get: { field.text },
                                                       set: { form.setText($0, for: field.id) }))
            if !field.option.description.isEmpty {
                Text(field.option.description).font(.caption).foregroundStyle(.secondary)
            }
            if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(suggestions) { choice in
                        Button {
                            form.setText(choice.value, for: field.id)
                            suggestions = []
                        } label: {
                            HStack(spacing: 6) {
                                Text(choice.name).font(.callout)
                                Spacer(minLength: 0)
                                if choice.name != choice.value {
                                    Text(choice.value).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plainHand)
                        .padding(.vertical, 3)
                        .padding(.horizontal, 6)
                    }
                }
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .task(id: field.text) {
            let query = field.text
            suggestions = []
            guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let fetched = await suggest(field.option.name, query)
            guard !Task.isCancelled, field.text == query else { return }
            suggestions = fetched
        }
    }
}
