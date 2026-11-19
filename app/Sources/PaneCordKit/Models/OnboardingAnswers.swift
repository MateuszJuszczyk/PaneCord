import Foundation

/// A member's answers to a guild's onboarding prompts. The core reads the form again before
/// sending, so this only has to be well formed against the form the sheet displayed.
public struct OnboardingAnswers: Equatable, Sendable {
    public var answers: [OnboardingAnswer]

    public init(answers: [OnboardingAnswer] = []) {
        self.answers = answers
    }

    /// One prompt's answer: the prompt and the options the member picked.
    public struct OnboardingAnswer: Equatable, Hashable, Sendable {
        public var promptID: Snowflake
        public var optionIDs: [Snowflake]
        public init(promptID: Snowflake, optionIDs: [Snowflake] = []) {
            self.promptID = promptID; self.optionIDs = optionIDs
        }
    }

    public enum ValidationFailure: Equatable, Sendable {
        case noPrompts
        case requiredPromptUnanswered(String)
        case tooManyOptions(String)
        case unknownPrompt
        case unknownOption(String)

        public var message: String {
            switch self {
            case .noPrompts:
                LocalizedString.string("members.onboarding.submit.noPrompts")
            case .requiredPromptUnanswered(let title):
                LocalizedString.string("members.onboarding.submit.requiredPromptUnanswered", title)
            case .tooManyOptions(let title):
                LocalizedString.string("members.onboarding.submit.tooManyOptions", title)
            case .unknownPrompt:
                LocalizedString.string("members.onboarding.submit.unknownPrompt")
            case .unknownOption(let title):
                LocalizedString.string("members.onboarding.submit.unknownOption", title)
            }
        }
    }

    /// Builds the answers from a form and the member's selections. A prompt with nothing
    /// selected is left out rather than sent empty, so a skipped optional prompt needs no
    /// special case.
    public static func build(
        form: GuildOnboarding,
        selections: [Snowflake: Set<Snowflake>]
    ) -> OnboardingAnswers {
        var answers: [OnboardingAnswer] = []
        for prompt in form.prompts where prompt.inOnboarding {
            guard let id = prompt.id else { continue }
            let chosen = prompt.options
                .compactMap(\.id)
                .filter { selections[id]?.contains($0) == true }
            if !chosen.isEmpty {
                answers.append(OnboardingAnswer(promptID: id, optionIDs: chosen))
            }
        }
        return OnboardingAnswers(answers: answers)
    }

    /// The first problem the core would refuse, or nil when the answers are acceptable.
    public func validationFailure(for form: GuildOnboarding) -> ValidationFailure? {
        let prompts = form.prompts.filter { $0.inOnboarding && $0.id != nil }
        if prompts.isEmpty { return .noPrompts }
        var seen: Set<Snowflake> = []
        for answer in answers {
            guard let prompt = prompts.first(where: { $0.id == answer.promptID }) else {
                return .unknownPrompt
            }
            guard seen.insert(answer.promptID).inserted else { return .unknownPrompt }
            if answer.optionIDs.isEmpty { continue }
            if prompt.singleSelect && answer.optionIDs.count > 1 {
                return .tooManyOptions(prompt.title)
            }
            let offered = Set(prompt.options.compactMap(\.id))
            for option in answer.optionIDs where !offered.contains(option) {
                return .unknownOption(prompt.title)
            }
        }
        for prompt in prompts where prompt.required {
            guard let id = prompt.id else { continue }
            if !seen.contains(id) { return .requiredPromptUnanswered(prompt.title) }
        }
        return nil
    }

    /// The prompts still owed an answer, so the sheet can name what is missing instead of
    /// failing at the service.
    public func unansweredRequired(in form: GuildOnboarding) -> [OnboardingPrompt] {
        let answered = Set(answers.filter { !$0.optionIDs.isEmpty }.map(\.promptID))
        return form.prompts.filter { prompt in
            guard prompt.inOnboarding, prompt.required, let id = prompt.id else { return false }
            return !answered.contains(id)
        }
    }
}
