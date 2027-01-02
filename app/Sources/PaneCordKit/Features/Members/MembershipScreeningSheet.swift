import SwiftUI

/// Guild membership screening: the description and the ordered form fields. Discord has no
/// partial update for this route, so Save replaces the whole form. The sheet checks the same
/// limits the core enforces, so a form it would reject never leaves the app.
struct MembershipScreeningSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    @State private var loading = true
    @State private var retry = 0
    @State private var description = ""
    @State private var fields: [ScreeningField] = []

    private var draft: MembershipScreening {
        MembershipScreening(guildID: guild, description: description.isEmpty ? nil : description,
                            fields: fields)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("members.screening.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("members.screening.done")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Divider()
            if loading {
                ProgressView(LocalizedString.string("members.screening.loading"))
                    .frame(maxWidth: .infinity, alignment: .center)
            } else {
                SheetScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(LocalizedString.string("members.screening.descriptionLabel"))
                                .font(.caption).foregroundStyle(.secondary)
                            TextEditor(text: $description)
                                .frame(height: 60)
                                .font(.body)
                                .accessibilityLabel(LocalizedString.string("members.screening.descriptionLabel"))
                            Text("\(description.count) / \(MembershipScreening.Limits.descriptionLength)")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        ForEach($fields) { $field in
                            fieldEditor($field)
                        }
                        Button(LocalizedString.string("members.screening.addField")) {
                            fields.append(ScreeningField())
                        }
                        .controlSize(.small)
                        .disabled(fields.count >= MembershipScreening.Limits.fieldCount)
                    }
                }
                .frame(height: 340)
                if let failure = draft.validationFailure {
                    Text(failure.message).font(.caption).foregroundStyle(.secondary)
                } else if let error = model.screeningError {
                    Text(error).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                HStack {
                    Button(LocalizedString.string("members.screening.reload")) {
                        Task { await load() }
                    }
                    .controlSize(.small)
                    .disabled(model.isLoadingScreening)
                    Spacer()
                    if model.isLoadingScreening {
                        ProgressView().controlSize(.small)
                    }
                    Button(LocalizedString.string("members.screening.save")) {
                        Task {
                            if await model.saveScreening(guild, description: description.isEmpty ? nil : description,
                                                         fields: fields) {
                                dismiss()
                            }
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.validationFailure != nil || model.isLoadingScreening)
                }
            }
        }
        .padding(16)
        .frame(width: 480)
        .task(id: retry) { await load() }
    }

    @ViewBuilder private func fieldEditor(_ field: Binding<ScreeningField>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("", selection: field.kind) {
                    ForEach(ScreeningField.Kind.allCases, id: \.self) { kind in
                        Text(ScreeningField(kind: kind).kindTitle).tag(kind)
                    }
                }
                .labelsHidden()
                .frame(width: 130)
                .accessibilityLabel(LocalizedString.string("members.screening.fieldKind"))
                TextField(LocalizedString.string("members.screening.fieldLabel"), text: field.label)
                    .textFieldStyle(.roundedBorder)
                Toggle(LocalizedString.string("members.screening.fieldRequired"), isOn: field.required)
                    .toggleStyle(.checkbox)
                Button {
                    fields.removeAll { $0.id == field.wrappedValue.id }
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.plainHand)
                .accessibilityLabel(LocalizedString.string("members.screening.removeField"))
            }
            if field.wrappedValue.kind == .textInput {
                TextField(LocalizedString.string("members.screening.placeholderLabel"),
                          text: Binding(get: { field.wrappedValue.placeholder ?? "" },
                                        set: { field.wrappedValue.placeholder = $0.isEmpty ? nil : $0 }))
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                TextField(LocalizedString.string("members.screening.choicesLabel"),
                          text: Binding(get: { field.wrappedValue.choices.joined(separator: ", ") },
                                        set: { field.wrappedValue.choices = $0.isEmpty ? [] : $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }))
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
            }
        }
        .padding(8)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    private func load() async {
        loading = true
        await model.loadScreening(guild: guild)
        if let form = model.screeningByGuild[guild] {
            description = form.description ?? ""
            fields = form.fields
        }
        loading = false
    }
}
