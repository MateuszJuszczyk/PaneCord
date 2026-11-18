import SwiftUI

/// Guild AutoModeration rules: one row per rule with its trigger, actions and exemptions.
/// The header opens a create form, and a row toggles, renames or deletes.
struct AutoModerationView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    @State private var loading = true
    @State private var retry = 0
    @State private var busy: Snowflake?
    @State private var renaming: Snowflake?
    @State private var renameText = ""
    @State private var confirming: AutoModRule?
    @State private var creating = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("AutoMod").font(.headline)
                Spacer()
                Button("New Rule…", systemImage: "plus") { creating = true }
                    .controlSize(.small)
                    .disabled(loading)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if loading {
                ProgressView("Loading rules…").frame(maxWidth: .infinity, alignment: .center)
            } else if !showsList {
                Text(model.autoModError ?? "This server has no AutoMod rules yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.autoModError != nil {
                    Button("Try Again") { retry += 1 }.controlSize(.small)
                }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(rules) { rule in
                            row(rule)
                        }
                    }
                }
                .frame(height: 320)
            }
            if let error = model.autoModError, showsList {
                HStack(spacing: 8) {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                    Button("Try Again") { retry += 1 }.controlSize(.small)
                }
            }
        }
        .padding(16)
        .frame(width: 460)
        .task(id: retry) { await load() }
        .sheet(isPresented: $creating) {
            AutoModRuleForm(guild: guild)
        }
        .confirmationDialog(
            confirming.map { "Delete \($0.name)?" } ?? "Delete rule?",
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible
        ) {
            if let rule = confirming {
                Button("Delete", role: .destructive) { delete(rule) }
            }
            Button("Cancel", role: .cancel) { confirming = nil }
        } message: {
            Text("The rule stops filtering this server. This cannot be undone.")
        }
    }

    private var rules: [AutoModRule] { model.autoModRulesByGuild[guild] ?? [] }

    private var showsList: Bool { !rules.isEmpty }

    private func row(_ rule: AutoModRule) -> some View {
        HStack(spacing: 8) {
            if renaming == rule.id {
                TextField("Rule name", text: $renameText)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 200)
                    .onSubmit { commitRename(rule) }
                Button("Save") { commitRename(rule) }.controlSize(.small)
                Button("Cancel") { renaming = nil }.controlSize(.small)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(rule.name)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                        badge(rule.triggerType.title)
                    }
                    Text(rule.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if renaming != rule.id {
                Toggle("Enabled", isOn: Binding(get: { rule.enabled }, set: { setEnabled(rule, $0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .disabled(busy != nil)
                    .help(rule.enabled ? "Disable this rule" : "Enable this rule")
                Menu {
                    Button("Rename…", systemImage: "pencil") { beginRename(rule) }
                    Divider()
                    Button("Delete", systemImage: "trash", role: .destructive) { confirming = rule }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(busy != nil)
                .help("Rule actions")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(.quaternary))
    }

    private func load() async {
        loading = true
        await model.loadAutoModRules(guild: guild)
        if Task.isCancelled { return }
        loading = false
    }

    private func setEnabled(_ rule: AutoModRule, _ enabled: Bool) {
        busy = rule.id
        Task {
            await model.setAutoModRuleEnabled(rule.id, enabled: enabled)
            busy = nil
        }
    }

    private func beginRename(_ rule: AutoModRule) {
        renaming = rule.id
        renameText = rule.name
    }

    private func commitRename(_ rule: AutoModRule) {
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        renaming = nil
        guard !name.isEmpty, name != rule.name else { return }
        busy = rule.id
        Task {
            await model.renameAutoModRule(rule.id, name: name)
            busy = nil
        }
    }

    private func delete(_ rule: AutoModRule) {
        confirming = nil
        busy = rule.id
        Task {
            await model.deleteAutoModRule(rule.id)
            busy = nil
        }
    }
}

/// The create form for one rule. Create stays disabled until the draft passes the same
/// checks the core applies, and a failed call keeps the form open with its input.
private struct AutoModRuleForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    @State private var draft = AutoModRuleDraft()
    @State private var saving = false

    /// The trigger kinds the form offers. Discord has no rule for the raw values in between.
    private static let triggerTypes: [AutoModRule.TriggerType] = [
        .keyword, .spam, .keywordPreset, .mentionSpam, .memberProfile,
    ]

    /// The guild's text channels, in sidebar order.
    private var textChannels: [Channel] {
        (model.channelsByGuild[guild] ?? [])
            .filter { $0.kind == .text }
            .sorted { $0.position < $1.position }
    }

    private var exemptableRoles: [Role] {
        model.exemptableRoles(guild: guild).sorted { $0.position > $1.position }
    }

    private var timeoutMinutes: Int { (draft.timeoutSeconds ?? 60) / 60 }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("New AutoMod Rule").font(.headline)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("Rule name", text: $draft.name)
                        .textFieldStyle(.roundedBorder)
                    Picker("Event", selection: $draft.eventType) {
                        Text("Message sent").tag(AutoModRule.EventType.messageSend)
                        Text("Member updated").tag(AutoModRule.EventType.memberUpdate)
                    }
                    .pickerStyle(.segmented)
                    Picker("Trigger", selection: Binding(
                        get: { draft.triggerType },
                        set: { setTrigger($0) }
                    )) {
                        ForEach(Self.triggerTypes, id: \.self) { type in
                            Text(type.title).tag(type)
                        }
                    }
                    .pickerStyle(.menu)
                    triggerFields
                    Divider()
                    Text("Actions").font(.caption).foregroundStyle(.secondary)
                    Toggle("Block the message", isOn: $draft.blockMessage)
                        .toggleStyle(.checkbox)
                    Toggle("Send an alert", isOn: Binding(
                        get: { draft.alertChannel != nil },
                        set: { draft.alertChannel = $0 ? textChannels.first?.id : nil }
                    ))
                    .toggleStyle(.checkbox)
                    if draft.alertChannel != nil {
                        Picker("Alert channel", selection: $draft.alertChannel) {
                            ForEach(textChannels) { channel in
                                Text("#\(channel.name)").tag(Optional(channel.id))
                            }
                        }
                        .pickerStyle(.menu)
                    }
                    Toggle("Time the member out", isOn: Binding(
                        get: { draft.timeoutSeconds != nil },
                        set: { draft.timeoutSeconds = $0 ? 60 : nil }
                    ))
                    .toggleStyle(.checkbox)
                    if draft.timeoutSeconds != nil {
                        Stepper(value: Binding(
                            get: { timeoutMinutes },
                            set: { draft.timeoutSeconds = $0 * 60 }
                        ), in: 1...40_320) {
                            Text("Timeout: \(timeoutMinutes) minute\(timeoutMinutes == 1 ? "" : "s")")
                        }
                    }
                    Divider()
                    ExemptionPicker(title: "Exempt roles",
                                    entries: exemptableRoles.map { (id: $0.id, name: $0.name) },
                                    selection: $draft.exemptRoles)
                    ExemptionPicker(title: "Exempt channels",
                                    entries: textChannels.map { (id: $0.id, name: "#\($0.name)") },
                                    selection: $draft.exemptChannels)
                    Toggle("Enabled", isOn: $draft.enabled)
                        .toggleStyle(.checkbox)
                }
            }
            .frame(height: 360)
            if let failure = draft.validationFailure {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let error = model.autoModError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button(saving ? "Creating…" : "Create") { create() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || draft.validationFailure != nil)
            }
        }
        .padding(16)
        .frame(width: 460)
        .task { await model.loadRoles(guild: guild) }
    }

    /// The fields the chosen trigger reads. A mention-spam rule starts at a limit the core
    /// accepts, and a preset rule starts on the first preset.
    @ViewBuilder private var triggerFields: some View {
        switch draft.triggerType {
        case .keyword:
            TokenListEditor(title: "Keywords", placeholder: "Add a keyword", tokens: $draft.keywords)
            TokenListEditor(title: "Regex patterns", placeholder: "Add a pattern", tokens: $draft.regexPatterns)
        case .keywordPreset:
            VStack(alignment: .leading, spacing: 4) {
                Text("Presets").font(.caption).foregroundStyle(.secondary)
                ForEach(AutoModPreset.allCases, id: \.self) { preset in
                    Toggle(preset.title, isOn: Binding(
                        get: { draft.presets.contains(preset) },
                        set: { on in
                            if on, !draft.presets.contains(preset) { draft.presets.append(preset) }
                            else if !on { draft.presets.removeAll { $0 == preset } }
                        }
                    ))
                    .toggleStyle(.checkbox)
                }
            }
        case .mentionSpam:
            Stepper(value: Binding(
                get: { draft.mentionLimit ?? 5 },
                set: { draft.mentionLimit = $0 }
            ), in: AutoModRuleDraft.mentionLimitRange) {
                Text("Mention limit: \(draft.mentionLimit ?? 5)")
            }
        default:
            EmptyView()
        }
    }

    private func setTrigger(_ type: AutoModRule.TriggerType) {
        draft.triggerType = type
        if type == .mentionSpam, draft.mentionLimit == nil { draft.mentionLimit = 5 }
        if type == .keywordPreset, draft.presets.isEmpty { draft.presets = [.profanity] }
    }

    private func create() {
        guard !saving, draft.validationFailure == nil else { return }
        saving = true
        Task {
            await model.createAutoModRule(draft, guild: guild)
            if !Task.isCancelled, model.autoModError == nil { dismiss() }
            saving = false
        }
    }
}

/// A list of short strings with an add field and a remove button per entry.
private struct TokenListEditor: View {
    var title: String
    var placeholder: String
    @Binding var tokens: [String]
    @State private var entry = ""

    private var trimmedEntry: String { entry.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            ForEach(Array(tokens.enumerated()), id: \.offset) { index, token in
                HStack(spacing: 6) {
                    Text(token)
                        .font(.system(size: 11.5, design: .monospaced))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Button { tokens.remove(at: index) } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                    .help("Remove")
                }
            }
            HStack(spacing: 6) {
                TextField(placeholder, text: $entry)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { add() }
                Button("Add") { add() }
                    .controlSize(.small)
                    .disabled(trimmedEntry.isEmpty)
            }
        }
    }

    private func add() {
        guard !trimmedEntry.isEmpty else { return }
        tokens.append(trimmedEntry)
        entry = ""
    }
}

/// A menu of toggles over the guild's roles or channels, labelled with the current count.
private struct ExemptionPicker: View {
    var title: String
    var entries: [(id: Snowflake, name: String)]
    @Binding var selection: [Snowflake]

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Menu(summary) {
                ForEach(entries, id: \.id) { entry in
                    Toggle(entry.name, isOn: Binding(
                        get: { selection.contains(entry.id) },
                        set: { on in
                            if on, !selection.contains(entry.id) { selection.append(entry.id) }
                            else if !on { selection.removeAll { $0 == entry.id } }
                        }
                    ))
                }
            }
            .controlSize(.small)
            .fixedSize()
            .disabled(entries.isEmpty)
        }
    }

    private var summary: String {
        switch selection.count {
        case 0: "None"
        case 1: entries.first { $0.id == selection[0] }?.name ?? "1 selected"
        default: "\(selection.count) selected"
        }
    }
}
