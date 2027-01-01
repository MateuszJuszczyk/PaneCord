import SwiftUI

/// Guild member prune: pick the inactivity window, optionally keep members holding chosen
/// roles, preview the count, then confirm. The sheet refuses a window the core would reject,
/// so an out-of-range prune never leaves the app.
struct GuildPruneSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    @State private var days = 7
    @State private var keptRoles: Set<Snowflake> = []
    @State private var confirming = false
    @State private var removed: Int?

    private var draft: GuildPrune { GuildPrune(guildID: guild, days: days, roles: keptRoles.sorted()) }
    private var count: Int? { model.pruneCountByGuild[guild] }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("members.prune.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("members.prune.done")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Divider()
            if let removed {
                Text(LocalizedString.string("members.prune.removed", removed))
                    .font(.callout)
                HStack {
                    Spacer()
                    Button(LocalizedString.string("members.prune.done")) { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
            } else {
                form
            }
        }
        .padding(16)
        .frame(width: 460)
        .task(id: days) { await model.loadPruneCount(guild: guild, days: days, roles: keptRoles.sorted()) }
    }

    @ViewBuilder private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(LocalizedString.string("members.prune.explainer"))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Text(LocalizedString.string("members.prune.daysLabel"))
                Stepper(value: $days, in: GuildPrune.minimumDays...GuildPrune.maximumDays) {
                    Text(LocalizedString.string("members.prune.days", days))
                }
                .accessibilityLabel(LocalizedString.string("members.prune.daysLabel"))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(LocalizedString.string("members.prune.keepRoles"))
                    .font(.caption).foregroundStyle(.secondary)
                SheetScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(model.exemptableRoles(guild: guild)) { role in
                            Toggle(isOn: Binding(get: { keptRoles.contains(role.id) },
                                                 set: { on in if on { keptRoles.insert(role.id) } else { keptRoles.remove(role.id) } })) {
                                Text(role.name)
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 120)
            }
            HStack {
                if model.isLoadingPrune {
                    ProgressView().controlSize(.small)
                } else if let count {
                    Text(LocalizedString.string("members.prune.count", count))
                        .font(.callout)
                }
                Spacer()
                Button(LocalizedString.string("members.prune.recount")) {
                    Task { await model.loadPruneCount(guild: guild, days: days, roles: keptRoles.sorted()) }
                }
                .controlSize(.small)
                .disabled(model.isLoadingPrune)
            }
            if let error = model.pruneError {
                Text(error).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button(LocalizedString.string("members.prune.begin")) { confirming = true }
                    .disabled(!draft.isValid || model.isLoadingPrune)
            }
        }
        .confirmationDialog(draft.confirmation(count: count), isPresented: $confirming) {
            Button(LocalizedString.string("members.prune.begin"), role: .destructive) {
                Task {
                    if let result = await model.beginPrune(guild: guild, days: days, roles: keptRoles.sorted()) {
                        removed = result
                    }
                }
            }
            Button(LocalizedString.string("members.prune.cancel"), role: .cancel) {}
        }
    }
}
