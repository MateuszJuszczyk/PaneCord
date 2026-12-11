import Foundation

/// One text input of a modal form, as the interaction callback describes it.
public struct ModalInput: Identifiable, Equatable, Sendable {
    /// Discord's text input styles.
    public enum Style: Int, Equatable, Sendable, CaseIterable {
        case short = 1
        case paragraph = 2
    }

    public var customID: String
    public var label: String
    public var style: Style
    public var required: Bool
    /// Discord's ceiling for the text this input accepts.
    public var maxLength: Int
    public var minLength: Int
    public var placeholder: String?
    /// The text the input starts with, which Discord may prefill.
    public var value: String

    public var id: String { customID }

    public init(customID: String, label: String, style: Style = .short, required: Bool = true,
                maxLength: Int = 4000, minLength: Int = 0, placeholder: String? = nil,
                value: String = "") {
        self.customID = customID
        self.label = label
        self.style = style
        self.required = required
        self.maxLength = maxLength
        self.minLength = minLength
        self.placeholder = placeholder
        self.value = value
    }

    /// Discord's own ceiling for one text input.
    public static let maximumLength = 4000

    /// One text input object. An input without a custom id or a label carries nothing to
    /// show, so it is dropped.
    static func parse(_ value: Any?) -> ModalInput? {
        guard let object = value as? [String: Any],
              let customID = object["custom_id"] as? String, !customID.isEmpty,
              let label = object["label"] as? String, !label.isEmpty else { return nil }
        let maxLength = min(max(1, object["max_length"] as? Int ?? maximumLength), maximumLength)
        let minLength = min(max(0, object["min_length"] as? Int ?? 0), maxLength)
        return ModalInput(customID: customID, label: label,
                          style: Style(rawValue: object["style"] as? Int ?? 1) ?? .short,
                          required: object["required"] as? Bool ?? true,
                          maxLength: maxLength, minLength: minLength,
                          placeholder: (object["placeholder"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                          value: object["value"] as? String ?? "")
    }
}

/// A modal form an application opened in answer to a command or a component press. The
/// callback body carries the title, the form's custom id and its text inputs; the
/// interaction context the client already knows supplies the ids a submit needs.
public struct ModalForm: Identifiable, Equatable, Sendable {
    /// The application that opened the form.
    public var applicationID: Snowflake
    /// The channel the interaction ran in.
    public var channel: Snowflake
    public var guild: Snowflake?
    public var title: String
    public var customID: String
    public var inputs: [ModalInput]

    public var id: String { customID }

    public init(applicationID: Snowflake, channel: Snowflake, guild: Snowflake? = nil,
                title: String, customID: String, inputs: [ModalInput]) {
        self.applicationID = applicationID
        self.channel = channel
        self.guild = guild
        self.title = title
        self.customID = customID
        self.inputs = inputs
    }

    /// Discord's ceiling for the text inputs one modal carries.
    public static let maximumInputs = 5

    /// Parses one modal callback payload. A payload without a custom id or without a
    /// readable text input has nothing to render and returns nil.
    public static func parse(_ payload: [String: Any]?, application: Snowflake, channel: Snowflake,
                             guild: Snowflake?) -> ModalForm? {
        guard let payload,
              let customID = payload["custom_id"] as? String, !customID.isEmpty else { return nil }
        var inputs: [ModalInput] = []
        for row in payload["components"] as? [Any] ?? [] {
            guard let row = row as? [String: Any], row["type"] as? Int == 1 else { continue }
            for child in row["components"] as? [Any] ?? [] {
                guard let child = child as? [String: Any], child["type"] as? Int == 4 else { continue }
                if let input = ModalInput.parse(child) { inputs.append(input) }
            }
        }
        guard !inputs.isEmpty else { return nil }
        // Values are keyed by custom id in the sheet and on submit, so a repeated id would
        // make two fields fight over one value. The form is ambiguous; refuse it whole.
        guard Set(inputs.map(\.customID)).count == inputs.count else { return nil }
        return ModalForm(applicationID: application, channel: channel, guild: guild,
                         title: payload["title"] as? String ?? "", customID: customID,
                         inputs: Array(inputs.prefix(maximumInputs)))
    }

    /// The text the sheet shows when the payload names no title.
    public var displayTitle: String {
        title.isEmpty ? LocalizedString.string("chat.modal.untitled") : title
    }

    /// The values a submit sends, in the order the form lists them.
    public func submission(_ values: [String: String]) -> [ModalInputValue] {
        inputs.map { ModalInputValue(customID: $0.customID, value: values[$0.customID] ?? $0.value) }
    }

    /// Why the form cannot be submitted yet, or nil when it can. A required input must
    /// carry text, and every input must stay inside its own length bounds.
    public func validationFailure(_ values: [String: String]) -> ModalValidationFailure? {
        for input in inputs {
            let text = values[input.customID] ?? input.value
            let count = text.count
            if input.required && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .required(input.label)
            }
            if count > input.maxLength { return .tooLong(input.label, input.maxLength) }
            if count > 0 && count < input.minLength { return .tooShort(input.label, input.minLength) }
        }
        return nil
    }
}

/// Why a modal form cannot be submitted.
public enum ModalValidationFailure: Equatable, Sendable {
    case required(String)
    case tooLong(String, Int)
    case tooShort(String, Int)

    /// The sentence the sheet shows under the form.
    public var message: String {
        switch self {
        case .required(let label):
            LocalizedString.string("chat.modal.required", label)
        case .tooLong(let label, let limit):
            LocalizedString.string("chat.modal.tooLong", label, limit)
        case .tooShort(let label, let limit):
            LocalizedString.string("chat.modal.tooShort", label, limit)
        }
    }
}

/// One filled-in text input a submit sends.
public struct ModalInputValue: Equatable, Sendable {
    public var customID: String
    public var value: String

    public init(customID: String, value: String) {
        self.customID = customID
        self.value = value
    }
}
