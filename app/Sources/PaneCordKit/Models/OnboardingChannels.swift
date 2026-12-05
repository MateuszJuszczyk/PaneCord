import Foundation

/// A preview of currently visible channels that match a member's onboarding picks.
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
    /// The candidate ids from the form, including ones absent from the visible channel list.
    public var unlockedChannelIDs: Set<Snowflake>

    public init(sections: [Section] = [], unlockedChannelIDs: Set<Snowflake> = []) {
        self.sections = sections
        self.unlockedChannelIDs = unlockedChannelIDs
    }

    public var isEmpty: Bool { sections.allSatisfy(\.channels.isEmpty) }

    /// The number of rows shown in the preview.
    public var channelCount: Int { sections.reduce(0) { $0 + $1.channels.count } }

    /// The channel ids the form associates with the given selections and defaults.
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

    /// Builds the preview using the guild's visibility-filtered channels and the age gate.
    public static func build(
        form: GuildOnboarding,
        selections: [Snowflake: Set<Snowflake>],
        channels: [Channel],
        ageRestriction: AgeRestriction = AgeRestriction()
    ) -> OnboardingChannelBrowser {
        let unlocked = unlockedChannelIDs(form: form, selections: selections)
        let eligible = channels.filter { !ageRestriction.needsConfirmation($0) }
        let rows = eligible
            .filter { unlocked.contains($0.id) && $0.kind != .category && $0.threadKind == nil }
            .sorted { $0.position < $1.position }
        let categories = eligible.filter { $0.kind == .category }.sorted { $0.position < $1.position }
        let categoryIDs = Set(categories.map(\.id))

        var sections: [Section] = []
        let loose = rows.filter { channel in
            guard let parent = channel.parentID else { return true }
            return !categoryIDs.contains(parent)
        }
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
