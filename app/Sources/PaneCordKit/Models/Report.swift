import Foundation

/// What a report is about. The wire names are Discord's menu types.
public enum ReportTargetKind: String, Sendable, Hashable, CaseIterable {
    case user, message

    /// The path segment of the reporting routes (`/reporting/menu/{kind}`).
    public var wireName: String { rawValue }
}

/// The thing being reported. A user report names only the user; a message report names
/// its channel and message, plus the guild outside direct messages.
public struct ReportTarget: Hashable, Sendable {
    public var kind: ReportTargetKind
    public var userID: Snowflake?
    public var channelID: Snowflake?
    public var messageID: Snowflake?
    /// The message's guild, or nil in a direct conversation.
    public var guildID: Snowflake?

    public init(kind: ReportTargetKind, userID: Snowflake? = nil, channelID: Snowflake? = nil,
                messageID: Snowflake? = nil, guildID: Snowflake? = nil) {
        self.kind = kind
        self.userID = userID
        self.channelID = channelID
        self.messageID = messageID
        self.guildID = guildID
    }

    public static func user(_ id: Snowflake) -> ReportTarget {
        ReportTarget(kind: .user, userID: id)
    }

    public static func message(channel: Snowflake, message: Snowflake, guild: Snowflake?) -> ReportTarget {
        ReportTarget(kind: .message, channelID: channel, messageID: message, guildID: guild)
    }

    /// Whether this target is usable: a user report needs the user, a message report
    /// needs both ids, and neither may carry the other shape's fields.
    public var isValid: Bool {
        switch kind {
        case .user:
            return (userID ?? 0) != 0 && channelID == nil && messageID == nil
        case .message:
            return (channelID ?? 0) != 0 && (messageID ?? 0) != 0 && userID == nil
        }
    }

    /// A stable identity for a sheet keyed by its target.
    public var id: String {
        switch kind {
        case .user: "user-\(userID ?? 0)"
        case .message: "message-\(channelID ?? 0)-\(messageID ?? 0)"
        }
    }
}

/// One choice on a questionnaire node and the node it leads to.
public struct ReportChild: Hashable, Sendable, Identifiable {
    public var name: String
    public var targetNodeID: Int64
    public var id: Int64 { targetNodeID }

    public init(name: String, targetNodeID: Int64) {
        self.name = name
        self.targetNodeID = targetNodeID
    }
}

/// One selectable dropdown option.
public struct ReportDropdownOption: Hashable, Sendable, Identifiable {
    public var value: String
    public var label: String
    public var id: String { value }

    public init(value: String, label: String) {
        self.value = value
        self.label = label
    }
}

/// One input element on a node. Only the fields its `kind` carries are filled.
public struct ReportElement: Hashable, Sendable {
    public var name: String
    /// The wire type: `checkbox`, `dropdown`, `free_text`, `text`, `message_preview`, …
    public var kind: String
    public var shouldSubmitData: Bool
    /// Checkbox rows as `[name, label, description?]`.
    public var checkboxOptions: [[String]]
    public var dropdownTitle: String?
    public var dropdownOptions: [ReportDropdownOption]
    public var freeTextTitle: String?
    public var freeTextSubtitle: String?
    public var freeTextPlaceholder: String?
    public var freeTextRows: UInt32?
    public var freeTextCharacterLimit: UInt32?
    public var freeTextPattern: String?
    public var textHeader: String?
    public var textBody: String?

    public init(name: String, kind: String, shouldSubmitData: Bool,
                checkboxOptions: [[String]] = [], dropdownTitle: String? = nil,
                dropdownOptions: [ReportDropdownOption] = [], freeTextTitle: String? = nil,
                freeTextSubtitle: String? = nil, freeTextPlaceholder: String? = nil,
                freeTextRows: UInt32? = nil, freeTextCharacterLimit: UInt32? = nil,
                freeTextPattern: String? = nil, textHeader: String? = nil, textBody: String? = nil) {
        self.name = name
        self.kind = kind
        self.shouldSubmitData = shouldSubmitData
        self.checkboxOptions = checkboxOptions
        self.dropdownTitle = dropdownTitle
        self.dropdownOptions = dropdownOptions
        self.freeTextTitle = freeTextTitle
        self.freeTextSubtitle = freeTextSubtitle
        self.freeTextPlaceholder = freeTextPlaceholder
        self.freeTextRows = freeTextRows
        self.freeTextCharacterLimit = freeTextCharacterLimit
        self.freeTextPattern = freeTextPattern
        self.textHeader = textHeader
        self.textBody = textBody
    }

    public var isCheckbox: Bool { kind == "checkbox" }
    public var isDropdown: Bool { kind == "dropdown" }
    public var isFreeText: Bool { kind == "free_text" }
    public var isText: Bool { kind == "text" }
    /// Elements the user fills in, as opposed to previews and progress displays.
    public var isInput: Bool { isCheckbox || isDropdown || isFreeText }
}

/// One questionnaire node.
public struct ReportNode: Hashable, Sendable, Identifiable {
    public var id: Int64
    public var key: String
    public var header: String
    public var subheader: String?
    public var info: String?
    /// Set on a submission node: the report type Discord records for this path.
    public var reportType: String?
    public var children: [ReportChild]
    public var elements: [ReportElement]
    /// `next`, `submit`, `done`, or `cancel`.
    public var buttonType: String?
    public var buttonTarget: Int64?
    public var isAutoSubmit: Bool
    public var isMultiSelectRequired: Bool

    public init(id: Int64, key: String, header: String, subheader: String? = nil,
                info: String? = nil, reportType: String? = nil,
                children: [ReportChild] = [], elements: [ReportElement] = [],
                buttonType: String? = nil, buttonTarget: Int64? = nil,
                isAutoSubmit: Bool = false, isMultiSelectRequired: Bool = false) {
        self.id = id
        self.key = key
        self.header = header
        self.subheader = subheader
        self.info = info
        self.reportType = reportType
        self.children = children
        self.elements = elements
        self.buttonType = buttonType
        self.buttonTarget = buttonTarget
        self.isAutoSubmit = isAutoSubmit
        self.isMultiSelectRequired = isMultiSelectRequired
    }

    public var isSubmit: Bool { buttonType == "submit" || isAutoSubmit }
    /// The input elements this node submits values for.
    public var inputElements: [ReportElement] { elements.filter { $0.isInput && $0.shouldSubmitData } }
}

/// The whole questionnaire for one report type.
public struct ReportMenu: Hashable, Sendable {
    public var name: String
    public var variant: String
    public var version: String
    public var language: String?
    public var rootNodeID: Int64
    public var successNodeID: Int64?
    public var failNodeID: Int64?
    /// Nodes by id, in the order Discord sent them (ascending id).
    public var nodes: [Int64: ReportNode]

    public init(name: String, variant: String, version: String, language: String? = nil,
                rootNodeID: Int64, successNodeID: Int64? = nil, failNodeID: Int64? = nil,
                nodes: [Int64: ReportNode]) {
        self.name = name
        self.variant = variant
        self.version = version
        self.language = language
        self.rootNodeID = rootNodeID
        self.successNodeID = successNodeID
        self.failNodeID = failNodeID
        self.nodes = nodes
    }

    public func node(_ id: Int64) -> ReportNode? { nodes[id] }
}

/// One value collected from an element: `value` for dropdown and free-text elements,
/// `rows` for checkbox elements (the selected `[name, label, description?]` rows).
public struct ReportElementValue: Hashable, Sendable {
    public var name: String
    public var value: String?
    public var rows: [[String]]

    public init(name: String, value: String? = nil, rows: [[String]] = []) {
        self.name = name
        self.value = value
        self.rows = rows
    }
}

/// One walked questionnaire, ready to submit.
public struct ReportSubmission: Hashable, Sendable {
    public var kind: ReportTargetKind
    public var target: ReportTarget
    public var version: String
    public var variant: String
    public var language: String?
    /// Visited node ids, root first and submission node last.
    public var breadcrumbs: [Int64]
    public var elements: [ReportElementValue]

    public init(kind: ReportTargetKind, target: ReportTarget, version: String, variant: String,
                language: String? = nil, breadcrumbs: [Int64], elements: [ReportElementValue]) {
        self.kind = kind
        self.target = target
        self.version = version
        self.variant = variant
        self.language = language
        self.breadcrumbs = breadcrumbs
        self.elements = elements
    }
}

/// One reason from the older reasons API, used when the questionnaire cannot load.
public struct ReportReason: Hashable, Sendable, Identifiable {
    public var reason: Int64
    public var label: String
    public var descriptionText: String
    public var id: Int64 { reason }

    public init(reason: Int64, label: String, descriptionText: String = "") {
        self.reason = reason
        self.label = label
        self.descriptionText = descriptionText
    }
}
