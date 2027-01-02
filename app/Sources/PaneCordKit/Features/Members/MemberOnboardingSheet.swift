import SwiftUI

/// The member's side of guild onboarding: the prompts the guild asks, with the options to pick.
/// The sheet checks the same answers the core would refuse, so an invalid submission never
/// leaves the app, and it names the required prompts still owed an answer.
struct MemberOnboardingSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    @State private var loading = true
    @State private var selections: [Snowflake: Set<Snowflake>] = [:]

    private var form: GuildOnboarding? { model.onboardingByGuild[guild] }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("members.onboarding.member.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("members.onboarding.member.cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Divider()
            if loading {
                ProgressView(LocalizedString.string("members.onboarding.loading"))
                    .frame(maxWidth: .infinity, alignment: .center)
            } else if let form, form.enabled {
                let prompts = form.prompts.filter(\.inOnboarding)
                if prompts.isEmpty {
                    emptyState
                } else {
                    SheetScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(prompts, id: \.self) { prompt in
                                promptSection(prompt)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 320)
                }
                Divider()
                channelBrowser(form)
                if !prompts.isEmpty {
                    Divider()
                    footer(form)
                }
            } else {
                emptyState
            }
        }
        .padding(16)
        .frame(width: 460)
        .task { await load() }
    }

    private var emptyState: some View {
        Text(LocalizedString.string("members.onboarding.member.empty"))
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func promptSection(_ prompt: OnboardingPrompt) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(prompt.title).font(.subheadline.weight(.semibold))
                if prompt.required {
                    Text("*").foregroundStyle(.red)
                        .accessibilityLabel(LocalizedString.string("members.onboarding.member.required"))
                }
                Spacer()
                if prompt.singleSelect {
                    Text(LocalizedString.string("members.onboarding.member.pickOne"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(prompt.options, id: \.self) { option in
                optionRow(prompt, option)
            }
        }
    }

    private func optionRow(_ prompt: OnboardingPrompt, _ option: OnboardingPromptOption) -> some View {
        let picked = isPicked(prompt, option)
        return Button {
            toggle(prompt, option)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: symbol(prompt, picked: picked))
                    .foregroundStyle(picked ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: 1) {
                    Text(option.title)
                    if !option.description.isEmpty {
                        Text(option.description).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plainHand)
        .accessibilityAddTraits(picked ? [.isSelected] : [])
    }

    private func symbol(_ prompt: OnboardingPrompt, picked: Bool) -> String {
        if prompt.singleSelect {
            return picked ? "largecircle.fill.circle" : "circle"
        }
        return picked ? "checkmark.square.fill" : "square"
    }

    /// Preview default channels and channels matching the current picks that the member can see.
    private func channelBrowser(_ form: GuildOnboarding) -> some View {
        let browser = OnboardingChannelBrowser.build(
            form: form,
            selections: selections,
            channels: model.channelsByGuild[guild] ?? [],
            ageRestriction: model.ageRestriction
        )
        return DisclosureGroup {
            if browser.isEmpty {
                Text(LocalizedString.string("members.onboarding.browse.empty"))
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
            } else {
                SheetScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(browser.sections) { section in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(section.title.uppercased())
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                ForEach(section.channels) { channel in
                                    HStack(spacing: 6) {
                                        Image(systemName: channel.kind.symbol)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .accessibilityHidden(true)
                                        Text(channel.name).font(.callout)
                                        Spacer(minLength: 0)
                                    }
                                    .accessibilityElement(children: .combine)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 120)
                .padding(.top, 4)
            }
        } label: {
            HStack(spacing: 6) {
                Text(LocalizedString.string("members.onboarding.browse.title"))
                    .font(.subheadline.weight(.semibold))
                Text(LocalizedString.string("members.onboarding.browse.count", browser.channelCount))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func footer(_ form: GuildOnboarding) -> some View {
        let answers = OnboardingAnswers.build(form: form, selections: selections)
        let missing = answers.unansweredRequired(in: form)
        return VStack(alignment: .leading, spacing: 6) {
            if let error = model.onboardingSubmitError {
                Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
            } else if !missing.isEmpty {
                Text(LocalizedString.string("members.onboarding.member.missing",
                                            missing.map(\.title).joined(separator: ", ")))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            HStack {
                Spacer()
                Button(LocalizedString.string("members.onboarding.member.submit")) {
                    Task { await submit(form) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.isSubmittingOnboarding)
            }
        }
    }

    private func isPicked(_ prompt: OnboardingPrompt, _ option: OnboardingPromptOption) -> Bool {
        guard let promptID = prompt.id, let optionID = option.id else { return false }
        return selections[promptID]?.contains(optionID) == true
    }

    /// A single-select prompt replaces its pick; a multi-select one toggles.
    private func toggle(_ prompt: OnboardingPrompt, _ option: OnboardingPromptOption) {
        guard let promptID = prompt.id, let optionID = option.id else { return }
        var picked = selections[promptID] ?? []
        if prompt.singleSelect {
            picked = picked.contains(optionID) ? [] : [optionID]
        } else if picked.contains(optionID) {
            picked.remove(optionID)
        } else {
            picked.insert(optionID)
        }
        selections[promptID] = picked
    }

    /// Reads the form and restores the options the member already picked, so reopening the
    /// sheet shows their answers instead of an empty form.
    private func load() async {
        loading = true
        await model.loadOnboarding(guild: guild)
        if let form = model.onboardingByGuild[guild] {
            let picked = Set(form.responses)
            var restored: [Snowflake: Set<Snowflake>] = [:]
            for prompt in form.prompts {
                guard let promptID = prompt.id else { continue }
                let chosen = prompt.options.compactMap(\.id).filter(picked.contains)
                if !chosen.isEmpty { restored[promptID] = Set(chosen) }
            }
            selections = restored
        }
        loading = false
    }

    private func submit(_ form: GuildOnboarding) async {
        let answers = OnboardingAnswers.build(form: form, selections: selections)
        if await model.submitOnboarding(answers, guild: guild) { dismiss() }
    }
}
