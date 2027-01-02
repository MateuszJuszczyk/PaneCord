import SwiftUI

/// Guild onboarding: the enable toggle, the default channels a new member starts with, the
/// mode, and the prompts with their options. The sheet checks the same limits the core
/// enforces, so an update it would reject never leaves the app.
struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    @State private var loading = true
    @State private var retry = 0
    @State private var saving = false
    @State private var enabled = false
    @State private var mode: UInt8 = 0
    @State private var defaultChannels: [Snowflake] = []
    @State private var prompts: [PromptRow] = []

    /// One editable prompt. `promptID` is carried through so a save keeps the prompt
    /// Discord already knows instead of replacing it.
    private struct PromptRow: Identifiable {
        let id = UUID()
        var promptID: Snowflake?
        var title = ""
        var singleSelect = false
        var required = false
        var inOnboarding = true
        var options: [OptionRow] = []
    }

    /// One editable option. The channel and role lists are carried through unchanged
    /// because the sheet edits only the text Discord requires.
    private struct OptionRow: Identifiable {
        let id = UUID()
        var optionID: Snowflake?
        var title = ""
        var description = ""
        var channelIDs: [Snowflake] = []
        var roleIDs: [Snowflake] = []
        var emojiID: Snowflake?
        var emojiName: String?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("members.onboarding.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("members.onboarding.done")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Divider()
            if loading {
                ProgressView(LocalizedString.string("members.onboarding.loading"))
                    .frame(maxWidth: .infinity, alignment: .center)
            } else {
                stateLine
                SheetScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle(LocalizedString.string("members.onboarding.enabledToggle"), isOn: $enabled)
                            .toggleStyle(.checkbox)
                        defaultChannelSection
                        modeSection
                        promptSection
                    }
                }
                .frame(height: 340)
                footer
            }
        }
        .padding(16)
        .frame(width: 640)
        .task(id: retry) { await load() }
    }

    /// A guild without a configuration is the normal case, so the sheet says so and still
    /// lets the user build one.
    @ViewBuilder
    private var stateLine: some View {
        if model.onboardingByGuild[guild] == nil, model.onboardingError == nil {
            Text(LocalizedString.string("members.onboarding.empty"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var defaultChannelSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(LocalizedString.string("members.onboarding.defaultChannelsSection"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(LocalizedString.string("members.onboarding.addChannel"), systemImage: "plus") {
                    addDefaultChannel()
                }
                .controlSize(.small)
                .disabled(defaultChannels.count >= GuildOnboarding.Limits.defaultChannelCount
                          || availableChannels.isEmpty)
            }
            Text(LocalizedString.string("members.onboarding.defaultChannelsHelp"))
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(Array(defaultChannels.enumerated()), id: \.offset) { index, _ in
                HStack(spacing: 6) {
                    Picker(LocalizedString.string("members.onboarding.channelField"),
                           selection: Binding(get: { defaultChannels[index] },
                                              set: { defaultChannels[index] = $0 })) {
                        ForEach(channelChoices(for: index)) { channel in
                            Text(channel.name).tag(channel.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    Button(LocalizedString.string("members.onboarding.remove"), systemImage: "minus.circle",
                           role: .destructive) {
                        defaultChannels.remove(at: index)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plainHand)
                    .help(LocalizedString.string("members.onboarding.removeChannelHelp"))
                }
            }
        }
    }

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(LocalizedString.string("members.onboarding.modeSection"))
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Picker(LocalizedString.string("members.onboarding.modeSection"), selection: $mode) {
                Text(LocalizedString.string("members.onboarding.modeDefault")).tag(UInt8(0))
                Text(LocalizedString.string("members.onboarding.modeAdvanced")).tag(UInt8(1))
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 220)
        }
    }

    private var promptSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(LocalizedString.string("members.onboarding.promptsSection"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(LocalizedString.string("members.onboarding.addPrompt"), systemImage: "plus") {
                    addPrompt()
                }
                .controlSize(.small)
                .disabled(prompts.count >= GuildOnboarding.Limits.promptCount)
            }
            ForEach($prompts) { $prompt in
                promptEditor($prompt)
            }
        }
    }

    private func promptEditor(_ prompt: Binding<PromptRow>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                TextField(LocalizedString.string("members.onboarding.promptTitleField"), text: prompt.title)
                    .textFieldStyle(.roundedBorder)
                Button(LocalizedString.string("members.onboarding.removePrompt"), systemImage: "minus.circle",
                       role: .destructive) {
                    prompts.removeAll { $0.id == prompt.wrappedValue.id }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plainHand)
                .help(LocalizedString.string("members.onboarding.removePromptHelp"))
            }
            HStack(spacing: 12) {
                Toggle(LocalizedString.string("members.onboarding.promptSingleSelect"),
                       isOn: prompt.singleSelect)
                Toggle(LocalizedString.string("members.onboarding.promptRequired"), isOn: prompt.required)
                Toggle(LocalizedString.string("members.onboarding.promptInOnboarding"),
                       isOn: prompt.inOnboarding)
            }
            .toggleStyle(.checkbox)
            .font(.caption)
            ForEach(prompt.options) { $option in
                optionEditor($option, prompt: prompt.wrappedValue.id)
            }
            Button(LocalizedString.string("members.onboarding.addOption"), systemImage: "plus") {
                addOption(to: prompt.wrappedValue.id)
            }
            .controlSize(.small)
            .disabled(prompt.wrappedValue.options.count >= GuildOnboarding.Limits.optionCount)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.4)))
    }

    private func optionEditor(_ option: Binding<OptionRow>, prompt: UUID) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                TextField(LocalizedString.string("members.onboarding.optionTitleField"), text: option.title)
                    .textFieldStyle(.roundedBorder)
                Button(LocalizedString.string("members.onboarding.removeOption"), systemImage: "minus.circle",
                       role: .destructive) {
                    removeOption(option.wrappedValue.id, from: prompt)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plainHand)
                .help(LocalizedString.string("members.onboarding.removeOptionHelp"))
            }
            TextField(LocalizedString.string("members.onboarding.optionDescriptionField"),
                      text: option.description)
                .textFieldStyle(.roundedBorder)
        }
        .padding(.leading, 8)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let failure = draft.validationFailure {
                Text(failure.message).font(.caption).foregroundStyle(.secondary)
            } else if let error = model.onboardingError {
                Text(error).font(.caption).foregroundStyle(.secondary)
                Button(LocalizedString.string("members.onboarding.tryAgain")) { retry += 1 }
                    .controlSize(.small)
            }
            Spacer(minLength: 0)
            Button(saving
                   ? LocalizedString.string("members.onboarding.saving")
                   : LocalizedString.string("members.onboarding.save")) { save() }
                .controlSize(.small)
                .disabled(saving || draft.validationFailure != nil)
        }
    }

    /// Text and announcement channels, in sidebar order.
    private var messageableChannels: [Channel] {
        (model.channelsByGuild[guild] ?? [])
            .filter(\.kind.isMessageable)
            .sorted { $0.position < $1.position }
    }

    /// The channels a row may offer: the ones no other row already uses, plus its own.
    private func channelChoices(for index: Int) -> [Channel] {
        let taken = Set(defaultChannels.enumerated().filter { $0.offset != index }.map(\.element))
        return messageableChannels.filter { !taken.contains($0.id) }
    }

    private var availableChannels: [Channel] {
        let taken = Set(defaultChannels)
        return messageableChannels.filter { !taken.contains($0.id) }
    }

    /// The configuration the sheet would save.
    private var draft: GuildOnboarding {
        GuildOnboarding(
            guildID: guild,
            enabled: enabled,
            defaultChannelIDs: defaultChannels,
            prompts: prompts.map { row in
                OnboardingPrompt(
                    id: row.promptID,
                    title: row.title,
                    singleSelect: row.singleSelect,
                    required: row.required,
                    inOnboarding: row.inOnboarding,
                    options: row.options.map { option in
                        OnboardingPromptOption(
                            id: option.optionID,
                            title: option.title,
                            description: option.description,
                            channelIDs: option.channelIDs,
                            roleIDs: option.roleIDs,
                            emojiID: option.emojiID,
                            emojiName: option.emojiName)
                    })
            },
            mode: mode)
    }

    private func load() async {
        loading = true
        await model.loadOnboarding(guild: guild)
        if Task.isCancelled { return }
        apply(model.onboardingByGuild[guild])
        loading = false
    }

    private func apply(_ configuration: GuildOnboarding?) {
        guard let configuration else {
            enabled = false
            mode = 0
            defaultChannels = []
            prompts = []
            return
        }
        enabled = configuration.enabled
        mode = configuration.mode
        defaultChannels = configuration.defaultChannelIDs
        prompts = configuration.prompts.map { prompt in
            PromptRow(
                promptID: prompt.id,
                title: prompt.title,
                singleSelect: prompt.singleSelect,
                required: prompt.required,
                inOnboarding: prompt.inOnboarding,
                options: prompt.options.map { option in
                    OptionRow(
                        optionID: option.id,
                        title: option.title,
                        description: option.description,
                        channelIDs: option.channelIDs,
                        roleIDs: option.roleIDs,
                        emojiID: option.emojiID,
                        emojiName: option.emojiName)
                })
        }
    }

    /// A row always carries a channel, so a save never drops one silently.
    private func addDefaultChannel() {
        guard defaultChannels.count < GuildOnboarding.Limits.defaultChannelCount,
              let channel = availableChannels.first else { return }
        defaultChannels.append(channel.id)
    }

    private func addPrompt() {
        guard prompts.count < GuildOnboarding.Limits.promptCount else { return }
        prompts.append(PromptRow())
    }

    private func addOption(to prompt: UUID) {
        guard let index = prompts.firstIndex(where: { $0.id == prompt }),
              prompts[index].options.count < GuildOnboarding.Limits.optionCount else { return }
        prompts[index].options.append(OptionRow())
    }

    private func removeOption(_ option: UUID, from prompt: UUID) {
        guard let index = prompts.firstIndex(where: { $0.id == prompt }) else { return }
        prompts[index].options.removeAll { $0.id == option }
    }

    private func save() {
        guard !saving, draft.validationFailure == nil else { return }
        let configuration = draft
        saving = true
        Task {
            await model.saveOnboarding(guild, enabled: configuration.enabled,
                                       defaultChannelIDs: configuration.defaultChannelIDs,
                                       prompts: configuration.prompts, mode: configuration.mode)
            if !Task.isCancelled, model.onboardingError == nil {
                apply(model.onboardingByGuild[guild])
            }
            saving = false
        }
    }
}
