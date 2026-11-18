import Foundation

/// The keyword presets Discord ships. The core sends them as raw bytes, so the draft keeps
/// the kinds and the client encodes them.
public enum AutoModPreset: UInt8, CaseIterable, Sendable {
    case profanity = 1
    case sexualContent = 2
    case slurs = 3

    public var title: String {
        switch self {
        case .profanity: "Profanity"
        case .sexualContent: "Sexual content"
        case .slurs: "Slurs"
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
        guard !name.isEmpty else { return "A rule needs a name." }
        guard name.count <= Self.nameLimit else {
            return "A rule name can be at most \(Self.nameLimit) characters."
        }
        guard eventType == .messageSend || eventType == .memberUpdate else {
            return "Pick a message or member event."
        }
        guard (1...6).contains(triggerType.rawValue) else { return "Pick a trigger type." }
        if triggerType == .keyword, keywords.isEmpty, regexPatterns.isEmpty {
            return "A keyword rule needs at least one keyword or regex pattern."
        }
        if triggerType == .keywordPreset, presets.isEmpty {
            return "A keyword-preset rule needs at least one preset."
        }
        if keywords.contains(where: { $0.count > Self.keywordLimit }) {
            return "A keyword can be at most \(Self.keywordLimit) characters."
        }
        if regexPatterns.contains(where: { $0.count > Self.regexLimit }) {
            return "A regex pattern can be at most \(Self.regexLimit) characters."
        }
        if allowList.contains(where: { $0.count > Self.keywordLimit }) {
            return "An allow-list entry can be at most \(Self.keywordLimit) characters."
        }
        if triggerType == .mentionSpam {
            guard let mentionLimit, Self.mentionLimitRange.contains(mentionLimit) else {
                return "A mention-spam rule needs a mention limit between "
                    + "\(Self.mentionLimitRange.lowerBound) and \(Self.mentionLimitRange.upperBound)."
            }
        }
        guard blockMessage || alertChannel != nil || timeoutSeconds != nil else {
            return "Add at least one action: block the message, alert a channel or time the member out."
        }
        if let timeoutSeconds, !Self.timeoutRange.contains(timeoutSeconds) {
            return "A timeout must be between \(Self.timeoutRange.lowerBound) seconds and 28 days."
        }
        return nil
    }

    /// One title per action the draft asks for, in the order the core reports them.
    public var actionTitles: [String] {
        var titles: [String] = []
        if blockMessage { titles.append("Block message") }
        if alertChannel != nil { titles.append("Send alert") }
        if timeoutSeconds != nil { titles.append("Timeout") }
        return titles
    }
}
