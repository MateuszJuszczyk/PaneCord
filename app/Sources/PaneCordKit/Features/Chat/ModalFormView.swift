import SwiftUI

/// The form an application opened in answer to a command or a component press. Discord
/// renders this as a modal over the client; this sheet is the same surface, and the client
/// submits it itself because the gateway never carries a modal.
struct ModalFormView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var form: ModalForm
    /// The text of every input, keyed by custom id. Seeded from the payload's own values.
    @State private var values: [String: String] = [:]
    @FocusState private var focused: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(form.displayTitle).font(.headline)
                Spacer()
                Button(LocalizedString.string("chat.modal.cancel")) { close() }
                    .keyboardShortcut(.cancelAction)
            }
            Divider()
            SheetScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(form.inputs) { input in
                        field(input)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 360)
            if let error = model.commandError {
                Text(error).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(LocalizedString.string("chat.modal.submit")) { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isSubmittingModal)
            }
        }
        .padding(16)
        .frame(width: 460, alignment: .leading)
        .onAppear {
            if values.isEmpty {
                values = Dictionary(uniqueKeysWithValues: form.inputs.map { ($0.customID, $0.value) })
            }
            focused = form.inputs.first?.customID
        }
    }

    @ViewBuilder private func field(_ input: ModalInput) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(input.label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                if input.required {
                    Text("*").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .accessibilityLabel(LocalizedString.string("chat.modal.requiredMark"))
                }
            }
            if input.style == .paragraph {
                TextEditor(text: binding(input))
                    .font(.body)
                    .frame(minHeight: 72)
                    .focused($focused, equals: input.customID)
                    .accessibilityLabel(input.label)
            } else {
                TextField(input.placeholder ?? "", text: binding(input))
                    .textFieldStyle(.roundedBorder)
                    .focused($focused, equals: input.customID)
                    .accessibilityLabel(input.label)
            }
            if let placeholder = input.placeholder, input.style == .paragraph {
                Text(placeholder).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func binding(_ input: ModalInput) -> Binding<String> {
        Binding(get: { values[input.customID] ?? "" },
                set: { values[input.customID] = String($0.prefix(input.maxLength)) })
    }

    private func submit() {
        Task {
            await model.submitModal(values)
            if model.modalForm == nil { dismiss() }
        }
    }

    private func close() {
        model.dismissModal()
        dismiss()
    }
}
