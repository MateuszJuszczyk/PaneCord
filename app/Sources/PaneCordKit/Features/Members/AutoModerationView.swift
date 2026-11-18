import SwiftUI

/// Guild AutoModeration rules: one row per rule with its trigger, actions and exemptions.
/// The core has no create route yet, so the sheet only toggles, renames and deletes.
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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("AutoMod").font(.headline)
                Spacer()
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
