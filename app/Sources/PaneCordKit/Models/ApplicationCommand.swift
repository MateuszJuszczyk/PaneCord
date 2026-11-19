import Foundation

/// One application command, projected for the composer. The core's FFI record stays behind
/// the service boundary.
public struct ApplicationCommand: Identifiable, Hashable, Sendable {
    /// Discord's command kinds. A kind this build does not know reads as `unknown`.
    public enum Kind: UInt8, Hashable, Sendable, CaseIterable {
        case unknown = 0
        case chatInput = 1
        case userContext = 2
        case messageContext = 3

        public var title: String {
            switch self {
            case .chatInput: "Chat input"
            case .userContext: "User context"
            case .messageContext: "Message context"
            case .unknown: "Unknown"
            }
        }
    }

    public let id: Snowflake
    /// The application that owns the command. A command without one cannot be invoked.
    public var applicationID: Snowflake?
    /// The guild the command belongs to, or nil for a global command.
    public var guildID: Snowflake?
    public var name: String
    public var description: String
    public var kind: Kind
    public var options: [CommandOption]

    public init(id: Snowflake, applicationID: Snowflake?, guildID: Snowflake? = nil,
                name: String, description: String, kind: Kind = .chatInput,
                options: [CommandOption] = []) {
        self.id = id
        self.applicationID = applicationID
        self.guildID = guildID
        self.name = name
        self.description = description
        self.kind = kind
        self.options = options
    }

    /// The options the form must collect before the command can be sent.
    public var requiredOptions: [CommandOption] { options.filter(\.required) }
    public var hasRequiredOptions: Bool { !requiredOptions.isEmpty }
    /// The text the composer inserts when the command is chosen.
    public var insert: String { "/\(name) " }
}

/// One option of an application command. Options nest, so a subcommand carries its own list.
public struct CommandOption: Identifiable, Hashable, Sendable {
    /// Discord's option kinds. A kind this build does not know reads as `unknown`.
    public enum Kind: UInt8, Hashable, Sendable, CaseIterable {
        case unknown = 0
        case string = 3
        case integer = 4
        case boolean = 5
        case user = 6
        case channel = 7
        case role = 8
        case mentionable = 9
        case number = 10
        case attachment = 11

        public var title: String {
            switch self {
            case .string: "Text"
            case .integer: "Whole number"
            case .boolean: "On or off"
            case .user: "User"
            case .channel: "Channel"
            case .role: "Role"
            case .mentionable: "User or role"
            case .number: "Number"
            case .attachment: "Attachment"
            case .unknown: "Unknown"
            }
        }

        /// True for the kinds the form collects as free text.
        public var isTextual: Bool { self == .string || self == .integer || self == .number }
    }

    public var id: String { name }
    public var name: String
    public var description: String
    public var kind: Kind
    public var required: Bool
    public var options: [CommandOption]
    public var choices: [CommandChoice]
    /// Whether the application answers autocomplete requests for this option. A fixed
    /// choice list wins over autocomplete, because the form can render it without a call.
    public var isAutocompletable: Bool

    public init(name: String, description: String, kind: Kind, required: Bool = false,
                options: [CommandOption] = [], choices: [CommandChoice] = [],
                isAutocompletable: Bool = false) {
        self.name = name
        self.description = description
        self.kind = kind
        self.required = required
        self.options = options
        self.choices = choices
        self.isAutocompletable = isAutocompletable
    }
}

/// One fixed value an option accepts. The value is the payload; the name is what the form shows.
public struct CommandChoice: Identifiable, Hashable, Sendable {
    public var id: String { value }
    public var name: String
    public var value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

/// One option value the client serialises into the interaction payload.
public struct CommandOptionValue: Hashable, Sendable {
    public var name: String
    public var value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}
