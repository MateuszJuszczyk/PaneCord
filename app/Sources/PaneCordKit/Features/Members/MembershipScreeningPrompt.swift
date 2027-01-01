import SwiftUI

/// The form a member must accept before a community server lets them in. Discord shows this
/// once, right after joining; the moderator side lives in `MembershipScreeningSheet`.
struct MembershipScreeningPrompt: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake

    @State private var terms: [String: Bool] = [:]
    @State private var texts: [String: String] = [:]
    @State private var missing: [String] = []

    private var form: MembershipScreening? { model.screeningByGuild[guild] }

    private var submission: ScreeningSubmission {
        guard let form else { return ScreeningSubmission(version: 0) }
        return ScreeningSubmission.build(screening: form, terms: terms, texts: texts)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(LocalizedString.string("members.screening.prompt.title")).font(.headline)
            if let form {
                if let description = form.description, !description.isEmpty {
                    Text(description)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                SheetScrollView(margin: 18) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(form.fields) { field in
                            row(field)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 240)
            } else {
                ProgressView(LocalizedString.string("members.screening.prompt.loading"))
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            if !missing.isEmpty {
                Text(LocalizedString.string("members.screening.prompt.missing", missing.joined(separator: ", ")))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error = model.screeningSubmitError {
                Text(error).font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Spacer()
                Button(LocalizedString.string("members.screening.prompt.submit")) { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(form == nil || model.isSubmittingScreening)
            }
        }
        .padding(18)
        .frame(width: 460)
        .task { await model.loadScreening(guild: guild) }
    }

    @ViewBuilder
    private func row(_ field: ScreeningField) -> some View {
        switch field.kind {
        case .terms:
            Toggle(isOn: Binding(
                get: { terms[field.label] ?? false },
                set: { terms[field.label] = $0; missing = [] }
            )) {
                HStack(spacing: 4) {
                    Text(field.label).font(.callout)
                    if field.required {
                        Text("*").font(.callout).foregroundStyle(.red)
                    }
                }
            }
            .toggleStyle(.checkbox)
        case .textInput:
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text(field.label).font(.callout)
                    if field.required {
                        Text("*").font(.callout).foregroundStyle(.red)
                    }
                }
                if field.choices.isEmpty {
                    TextField(field.placeholder ?? "", text: Binding(
                        get: { texts[field.label] ?? "" },
                        set: { texts[field.label] = $0; missing = [] }
                    ))
                    .textFieldStyle(.roundedBorder)
                } else {
                    Picker("", selection: Binding(
                        get: { texts[field.label] ?? "" },
                        set: { texts[field.label] = $0; missing = [] }
                    )) {
                        Text(LocalizedString.string("members.screening.prompt.choose")).tag("")
                        ForEach(field.choices, id: \.self) { choice in
                            Text(choice).tag(choice)
                        }
                    }
                    .labelsHidden()
                }
            }
        }
    }

    private func submit() {
        guard let form else { return }
        let draft = submission
        let unanswered = draft.missingRequired(in: form)
        guard unanswered.isEmpty else {
            missing = unanswered
            return
        }
        missing = []
        Task {
            if await model.submitScreening(draft, guild: guild) { dismiss() }
        }
    }
}
