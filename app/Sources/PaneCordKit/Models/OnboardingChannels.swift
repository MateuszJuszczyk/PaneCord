import Foundation

/// The channels a member unlocks by answering a guild's onboarding prompts, grouped the way the
/// sidebar groups them. Discord shows this list as the last step of onboarding, so a member sees
/// what their picks actually open before they land in the server.
///
/// The set is the guild's default channels plus the channels of every option the member picked.
/// A prompt that is not shown during onboarding contributes nothing, and an option the member
/// did not pick contributes nothing, so the list tracks the form live as they answer.
public struct OnboardingChannelBrowser: Equatable, Sendable {
    /// One category's worth of unlocked channels. `id` is the category's id, or nil for the
    /// channels that sit outside any category.
    public struct Section: Identifiable, Equatable, Sendable {
        public var id: Snowflake?
        public var title: String
        public var channels: [Channel]

        public init(id: Snowflake?, title: String, channels: [Channel]) {
            self.id = id; self.title = title; self.channels = channels
        }
    }

    public var sections: [Section]
    /// Every channel id the member unlocks, including ones the guild's channel list does not
    /// resolve — a channel deleted since the form was written still counts as unlocked.
    public var unlockedChannelIDs: Set<Snowflake>

    public init(sections: [Section] = [], unlockedChannelIDs: Set<Snowflake> = []) {
        self.sections = sections
        self.unlockedChannelIDs = unlockedChannelIDs
    }

    public var isEmpty: Bool { sections.allSatisfy(\.channels.isEmpty) }

    /// How many channels the member would see, counted from the resolved rows rather than from
    /// `unlockedChannelIDs`, so a stale id is not promised to them.
    public var channelCount: Int { sections.reduce(0) { $0 + $1.channels.count } }

    /// The channel ids the member unlocks for the given selections.
    public static func unlockedChannelIDs(
        form: GuildOnboarding,
        selections: [Snowflake: Set<Snowflake>]
    ) -> Set<Snowflake> {
        var unlocked = Set(form.defaultChannelIDs)
        for prompt in form.prompts where prompt.inOnboarding {
            guard let promptID = prompt.id, let picked = selections[promptID], !picked.isEmpty else { continue }
            for option in prompt.options where option.id.map(picked.contains) == true {
                unlocked.formUnion(option.channelIDs)
            }
        }
        return unlocked
    }

    /// Builds the browser from the form, the member's selections and the guild's channel list.
    /// Categories are used for grouping only, so a category is never a row of its own, and a
    /// category whose channels are all locked is dropped rather than shown empty.
    public static func build(
        form: GuildOnboarding,
        selections: [Snowflake: Set<Snowflake>],
        channels: [Channel]
    ) -> OnboardingChannelBrowser {
        let unlocked = unlockedChannelIDs(form: form, selections: selections)
        let rows = channels
            .filter { unlocked.contains($0.id) && $0.kind != .category && $0.threadKind == nil }
            .sorted { $0.position < $1.position }
        let categories = channels.filter { $0.kind == .category }.sorted { $0.position < $1.position }

        var sections: [Section] = []
        let loose = rows.filter { $0.parentID == nil }
        if !loose.isEmpty {
            sections.append(Section(id: nil,
                                    title: LocalizedString.string("members.onboarding.browse.uncategorised"),
                                    channels: loose))
        }
        for category in categories {
            let grouped = rows.filter { $0.parentID == category.id }
            if !grouped.isEmpty {
                sections.append(Section(id: category.id, title: category.name, channels: grouped))
            }
        }
        return OnboardingChannelBrowser(sections: sections, unlockedChannelIDs: unlocked)
    }
}
