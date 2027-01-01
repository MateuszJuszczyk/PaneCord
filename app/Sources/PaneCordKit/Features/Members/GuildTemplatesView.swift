import SwiftUI

/// The guild's templates, one row per template with its description and how many servers
/// were made from it. The form below creates a server from a template code and selects it.
struct GuildTemplatesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    @State private var loading = true
    @State private var retry = 0
    @State private var code = ""
    @State private var name = ""
    @State private var creating = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("members.templates.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("members.templates.done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if loading {
                ProgressView(LocalizedString.string("members.templates.loading")).frame(maxWidth: .infinity, alignment: .center)
            } else if templates.isEmpty {
                Text(model.templateError ?? LocalizedString.string("members.templates.empty"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.templateError != nil {
                    Button(LocalizedString.string("members.templates.tryAgain")) { retry += 1 }.controlSize(.small)
                }
            } else {
                SheetScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(templates, id: \.code) { template in
                            row(template)
                        }
                    }
                }
                .frame(height: 320)
                if let error = model.templateError {
                    HStack(spacing: 8) {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                        Button(LocalizedString.string("members.templates.tryAgain")) { retry += 1 }.controlSize(.small)
                    }
                }
            }
            Divider()
            createForm
        }
        .padding(16)
        .frame(width: 460)
        .task(id: retry) { await load() }
    }

    private var templates: [GuildTemplate] { model.guildTemplatesByGuild[guild] ?? [] }

    private var createForm: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(LocalizedString.string("members.templates.createSection")).font(.subheadline.weight(.semibold))
            TextField(LocalizedString.string("members.templates.codeField"), text: $code)
                .textFieldStyle(.roundedBorder)
                .onSubmit { create() }
            TextField(LocalizedString.string("members.templates.nameField"), text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit { create() }
            HStack(spacing: 8) {
                Spacer()
                Button(creating
                       ? LocalizedString.string("members.templates.creating")
                       : LocalizedString.string("members.templates.create")) { create() }
                    .controlSize(.small)
                    .keyboardShortcut(.defaultAction)
                    .disabled(creating || !canCreate)
            }
        }
    }

    private func row(_ template: GuildTemplate) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(template.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                if let description = template.description, !description.isEmpty {
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            Text(template.usageText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Button(LocalizedString.string("members.templates.use")) { code = template.code }
                .controlSize(.small)
                .help(LocalizedString.string("members.templates.useHelp"))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var canCreate: Bool {
        !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func load() async {
        loading = true
        await model.guildTemplates(for: guild)
        if Task.isCancelled { return }
        loading = false
    }

    private func create() {
        guard canCreate, !creating else { return }
        creating = true
        Task {
            let created = await model.createGuildFromTemplate(code: code, name: name)
            if !Task.isCancelled, created != nil {
                code = ""
                name = ""
                dismiss()
            }
            creating = false
        }
    }
}
