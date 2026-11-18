import Foundation

/// The keyword presets Discord ships. The core sends them as raw bytes, so the draft keeps
/// the kinds and the client encodes them.
public enum AutoModPreset: UInt8, CaseIterable, Sendable {
    case profanity = 1
    case sexualContent = 2
    case slurs = 3

    public var title: String {
        switch self {
        case .profanity: LocalizedString.string("members.automod.preset.profanity")
        case .sexualContent: LocalizedString.string("members.automod.preset.sexualContent")
        case .slurs: LocalizedString.string("members.automod.preset.slurs")
        }
    }
}

/// The fields a create call sends for one AutoModeration rule. `validationFailure` mirrors
/// the limits the core enforces, so a draft the sheet rejects never reaches the service.
public struct AutoModRuleDraft: Hashable, Sendable {
    /// Discord's cap on a rule name.
    public static let nameLimit = 100
    /// Discord's cap on one keyword or allow-list entry.
    public static let keywordLimit = 60
    /// Discord's cap on one regex pattern.
    public static let regexLimit = 260
    /// The mention cap a mention-spam rule may set.
    public static let mentionLimitRange = 1...100
    /// Discord's timeout bounds: one minute to 28 days.
    public static let timeoutRange = 60...2_419_200

    public var name: String
    public var eventType: AutoModRule.EventType
    public var triggerType: AutoModRule.TriggerType
    /// The keywords a keyword rule matches.
    public var keywords: [String]
    /// The regex patterns a keyword rule matches.
    public var regexPatterns: [String]
    /// The presets a keyword-preset rule enables.
    public var presets: [AutoModPreset]
    /// The words a keyword rule lets through.
    public var allowList: [String]
    /// The mention cap a mention-spam rule enforces.
    public var mentionLimit: Int?
    public var blockMessage: Bool
    /// The channel an alert action posts into.
    public var alertChannel: Snowflake?
    /// How long a timeout action lasts, in seconds.
    public var timeoutSeconds: Int?
    public var exemptRoles: [Snowflake]
    public var exemptChannels: [Snowflake]
    public var enabled: Bool

    public init(name: String = "", eventType: AutoModRule.EventType = .messageSend,
                triggerType: AutoModRule.TriggerType = .keyword, keywords: [String] = [],
                regexPatterns: [String] = [], presets: [AutoModPreset] = [], allowList: [String] = [],
                mentionLimit: Int? = nil, blockMessage: Bool = true, alertChannel: Snowflake? = nil,
                timeoutSeconds: Int? = nil, exemptRoles: [Snowflake] = [], exemptChannels: [Snowflake] = [],
                enabled: Bool = true) {
        self.name = name; self.eventType = eventType; self.triggerType = triggerType
        self.keywords = keywords; self.regexPatterns = regexPatterns; self.presets = presets
        self.allowList = allowList; self.mentionLimit = mentionLimit
        self.blockMessage = blockMessage; self.alertChannel = alertChannel
        self.timeoutSeconds = timeoutSeconds
        self.exemptRoles = exemptRoles; self.exemptChannels = exemptChannels
        self.enabled = enabled
    }

    /// The first limit the draft breaks, or nil when the core would accept it.
    public var validationFailure: String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return LocalizedString.string("members.automod.validation.nameRequired") }
        guard name.count <= Self.nameLimit else {
            return LocalizedString.string("members.automod.validation.nameTooLong", Self.nameLimit)
        }
        guard eventType == .messageSend || eventType == .memberUpdate else {
            return LocalizedString.string("members.automod.validation.eventRequired")
        }
        guard (1...6).contains(triggerType.rawValue) else {
            return LocalizedString.string("members.automod.validation.triggerRequired")
        }
        if triggerType == .keyword, keywords.isEmpty, regexPatterns.isEmpty {
            return LocalizedString.string("members.automod.validation.keywordRequired")
        }
        if triggerType == .keywordPreset, presets.isEmpty {
            return LocalizedString.string("members.automod.validation.presetRequired")
        }
        if keywords.contains(where: { $0.count > Self.keywordLimit }) {
            return LocalizedString.string("members.automod.validation.keywordTooLong", Self.keywordLimit)
        }
        if regexPatterns.contains(where: { $0.count > Self.regexLimit }) {
            return LocalizedString.string("members.automod.validation.regexTooLong", Self.regexLimit)
        }
        if allowList.contains(where: { $0.count > Self.keywordLimit }) {
            return LocalizedString.string("members.automod.validation.allowListTooLong", Self.keywordLimit)
        }
        if triggerType == .mentionSpam {
            guard let mentionLimit, Self.mentionLimitRange.contains(mentionLimit) else {
                return LocalizedString.string("members.automod.validation.mentionLimitRange",
                                              Self.mentionLimitRange.lowerBound,
                                              Self.mentionLimitRange.upperBound)
            }
        }
        guard blockMessage || alertChannel != nil || timeoutSeconds != nil else {
            return LocalizedString.string("members.automod.validation.actionRequired")
        }
        if let timeoutSeconds, !Self.timeoutRange.contains(timeoutSeconds) {
            return LocalizedString.string("members.automod.validation.timeoutRange", Self.timeoutRange.lowerBound)
        }
        return nil
    }

    /// One title per action the draft asks for, in the order the core reports them.
    public var actionTitles: [String] {
        var titles: [String] = []
        if blockMessage { titles.append(LocalizedString.string("members.automod.action.blockMessage")) }
        if alertChannel != nil { titles.append(LocalizedString.string("members.automod.action.sendAlert")) }
        if timeoutSeconds != nil { titles.append(LocalizedString.string("members.automod.action.timeout")) }
        return titles
    }
}
