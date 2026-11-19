import Foundation

/// One row of a guild's membership screening form. Discord accepts exactly two kinds:
/// a terms checkbox and a free-text input.
public struct ScreeningField: Identifiable, Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable, CaseIterable {
        case terms
        case textInput
    }
    public var id: UUID
    public var kind: Kind
    public var label: String
    public var required: Bool
    public var placeholder: String?
    public var choices: [String]

    public init(id: UUID = UUID(), kind: Kind = .terms, label: String = "", required: Bool = true,
                placeholder: String? = nil, choices: [String] = []) {
        self.id = id; self.kind = kind; self.label = label
        self.required = required; self.placeholder = placeholder; self.choices = choices
    }

    public var kindTitle: String {
        switch kind {
        case .terms: LocalizedString.string("members.screening.kind.terms")
        case .textInput: LocalizedString.string("members.screening.kind.textInput")
        }
    }
}

/// A guild's membership screening form. Discord has no partial update for this route,
/// so a save replaces every field.
public struct MembershipScreening: Hashable, Sendable {
    public var guildID: Snowflake
    public var version: UInt64
    public var description: String?
    public var fields: [ScreeningField]

    public init(guildID: Snowflake, version: UInt64 = 0, description: String? = nil,
                fields: [ScreeningField] = []) {
        self.guildID = guildID; self.version = version
        self.description = description; self.fields = fields
    }

    /// The limits the core enforces, so the sheet refuses a save it would reject.
    public enum Limits {
        public static let fieldCount = 5
        public static let labelLength = 45
        public static let descriptionLength = 300
        public static let placeholderLength = 100
        public static let choiceCount = 10
    }

    public enum ValidationFailure: Equatable, Sendable {
        case noFields
        case tooManyFields
        case labelRequired
        case labelTooLong
        case descriptionTooLong
        case placeholderTooLong
        case tooManyChoices
        case choiceEmpty
        case choiceTooLong
        case controlCharacter
        case termsWithPlaceholder
        case termsWithChoices

        public var message: String {
            switch self {
            case .noFields: LocalizedString.string("members.screening.validation.noFields")
            case .tooManyFields:
                LocalizedString.string("members.screening.validation.tooManyFields", Limits.fieldCount)
            case .labelRequired: LocalizedString.string("members.screening.validation.labelRequired")
            case .labelTooLong:
                LocalizedString.string("members.screening.validation.labelTooLong", Limits.labelLength)
            case .descriptionTooLong:
                LocalizedString.string("members.screening.validation.descriptionTooLong", Limits.descriptionLength)
            case .placeholderTooLong:
                LocalizedString.string("members.screening.validation.placeholderTooLong", Limits.placeholderLength)
            case .tooManyChoices:
                LocalizedString.string("members.screening.validation.tooManyChoices", Limits.choiceCount)
            case .choiceEmpty: LocalizedString.string("members.screening.validation.choiceEmpty")
            case .choiceTooLong:
                LocalizedString.string("members.screening.validation.choiceTooLong", Limits.placeholderLength)
            case .controlCharacter: LocalizedString.string("members.screening.validation.controlCharacter")
            case .termsWithPlaceholder: LocalizedString.string("members.screening.validation.termsWithPlaceholder")
            case .termsWithChoices: LocalizedString.string("members.screening.validation.termsWithChoices")
            }
        }
    }

    /// The first limit this form breaks, or nil when the core would accept it.
    public var validationFailure: ValidationFailure? {
        if fields.isEmpty { return .noFields }
        if fields.count > Limits.fieldCount { return .tooManyFields }
        if let description, description.count > Limits.descriptionLength { return .descriptionTooLong }
        if let description, Self.hasControlCharacter(description) { return .controlCharacter }
        for field in fields {
            let label = field.label.trimmingCharacters(in: .whitespacesAndNewlines)
            if label.isEmpty { return .labelRequired }
            if label.count > Limits.labelLength { return .labelTooLong }
            if Self.hasControlCharacter(field.label) { return .controlCharacter }
            if let placeholder = field.placeholder {
                if placeholder.count > Limits.placeholderLength { return .placeholderTooLong }
                if Self.hasControlCharacter(placeholder) { return .controlCharacter }
            }
            if field.choices.count > Limits.choiceCount { return .tooManyChoices }
            for choice in field.choices {
                if choice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .choiceEmpty }
                if choice.count > Limits.placeholderLength { return .choiceTooLong }
                if Self.hasControlCharacter(choice) { return .controlCharacter }
            }
            if field.kind == .terms {
                if field.placeholder != nil { return .termsWithPlaceholder }
                if !field.choices.isEmpty { return .termsWithChoices }
            }
        }
        return nil
    }

    /// A newline is allowed; every other control character is not.
    static func hasControlCharacter(_ value: String) -> Bool {
        value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) && $0 != "\n" }
    }
}
