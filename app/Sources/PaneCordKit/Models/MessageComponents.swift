import Foundation

/// One emoji a component carries: a unicode character, or a custom emoji by id.
public struct ComponentEmoji: Hashable, Sendable {
    /// The character for a unicode emoji, the name for a custom one.
    public var name: String?
    public var id: Snowflake?
    public var animated: Bool

    public init(name: String? = nil, id: Snowflake? = nil, animated: Bool = false) {
        self.name = name; self.id = id; self.animated = animated
    }

    /// The character a unicode emoji shows; nil for a custom one.
    public var character: String? { id == nil ? name : nil }

    /// The custom emoji, with the CDN URL its image loads from.
    public var custom: CustomEmoji? {
        guard let id, id != 0 else { return nil }
        let suffix = animated ? "gif" : "png"
        return CustomEmoji(id: id, name: name ?? "", animated: animated,
                           url: URL(string: "https://cdn.discordapp.com/emojis/\(id).\(suffix)?size=96"))
    }

    /// The text a reader says aloud.
    public var spoken: String { name ?? "" }

    /// One `emoji` object. A payload with neither a name nor an id carries nothing.
    static func parse(_ value: Any?) -> ComponentEmoji? {
        guard let object = value as? [String: Any] else { return nil }
        let name = (object["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let id = snowflake(object["id"])
        guard name != nil || id != nil else { return nil }
        return ComponentEmoji(name: name, id: id, animated: object["animated"] as? Bool ?? false)
    }
}

/// A snowflake as Discord sends it: a string, or a number in a hand-written payload.
private func snowflake(_ value: Any?) -> Snowflake? {
    if let text = value as? String { return Snowflake(text) }
    if let number = value as? NSNumber { return number.uint64Value }
    return nil
}

/// One button of an action row.
public struct MessageButton: Equatable, Sendable {
    /// Discord's button styles. `link` opens a url and posts nothing.
    public enum Style: Int, Equatable, Sendable, CaseIterable {
        case primary = 1, secondary = 2, success = 3, danger = 4, link = 5
    }

    public var style: Style
    public var label: String
    public var emoji: ComponentEmoji?
    public var disabled: Bool
    /// The id a press posts back. Nil for a link button.
    public var customID: String?
    /// The destination a link button opens. Nil for every other style.
    public var url: URL?

    public init(style: Style, label: String, emoji: ComponentEmoji? = nil, disabled: Bool = false,
                customID: String? = nil, url: URL? = nil) {
        self.style = style; self.label = label; self.emoji = emoji; self.disabled = disabled
        self.customID = customID; self.url = url
    }

    /// The text the control shows: its label, or the emoji when the label is empty.
    public var title: String { label.isEmpty ? (emoji?.spoken ?? "") : label }

    /// One button object. A link button carries a url and no custom id; every other style
    /// carries a custom id and no url, so a payload that mixes them is rejected.
    static func parse(_ object: [String: Any]) -> MessageButton? {
        guard let rawStyle = object["style"] as? Int, let style = Style(rawValue: rawStyle) else { return nil }
        let label = object["label"] as? String ?? ""
        let emoji = ComponentEmoji.parse(object["emoji"])
        guard !label.isEmpty || emoji != nil else { return nil }
        let disabled = object["disabled"] as? Bool ?? false
        let customID = (object["custom_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let url = (object["url"] as? String).flatMap { URL(string: $0) }
        if style == .link {
            guard let url, url.scheme != nil, customID == nil else { return nil }
            return MessageButton(style: style, label: label, emoji: emoji, disabled: disabled, url: url)
        }
        guard let customID, url == nil else { return nil }
        return MessageButton(style: style, label: label, emoji: emoji, disabled: disabled, customID: customID)
    }
}

/// One option of a string select.
public struct MessageSelectOption: Hashable, Sendable {
    public var label: String
    public var description: String?
    public var emoji: ComponentEmoji?
    public var value: String

    public init(label: String, description: String? = nil, emoji: ComponentEmoji? = nil, value: String) {
        self.label = label; self.description = description; self.emoji = emoji; self.value = value
    }

    static func parse(_ value: Any) -> MessageSelectOption? {
        guard let object = value as? [String: Any],
              let label = object["label"] as? String, !label.isEmpty,
              let option = object["value"] as? String, !option.isEmpty else { return nil }
        return MessageSelectOption(label: label,
                                   description: (object["description"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                                   emoji: ComponentEmoji.parse(object["emoji"]), value: option)
    }
}

/// One select menu of an action row. The user, role, mentionable and channel kinds carry no
/// options: Discord resolves those from the guild, so `options` stays empty for them.
public struct MessageSelect: Equatable, Sendable {
    public enum Kind: Int, Equatable, Sendable, CaseIterable {
        case string = 3, user = 5, role = 6, mentionable = 7, channel = 8
    }

    public var kind: Kind
    public var customID: String
    public var placeholder: String?
    public var options: [MessageSelectOption]
    public var minValues: Int
    public var maxValues: Int
    public var disabled: Bool

    public init(kind: Kind, customID: String, placeholder: String? = nil, options: [MessageSelectOption] = [],
                minValues: Int = 1, maxValues: Int = 1, disabled: Bool = false) {
        self.kind = kind; self.customID = customID; self.placeholder = placeholder; self.options = options
        self.minValues = minValues; self.maxValues = maxValues; self.disabled = disabled
    }

    /// The text the control shows when the payload names no placeholder.
    public var title: String { placeholder ?? LocalizedString.string("chat.components.selectPlaceholder") }

    static func parse(_ object: [String: Any]) -> MessageSelect? {
        guard let rawKind = object["type"] as? Int, let kind = Kind(rawValue: rawKind),
              let customID = object["custom_id"] as? String, !customID.isEmpty else { return nil }
        let options = (object["options"] as? [Any])?.compactMap(MessageSelectOption.parse) ?? []
        let maxValues = max(1, object["max_values"] as? Int ?? 1)
        let minValues = min(max(0, object["min_values"] as? Int ?? 1), maxValues)
        return MessageSelect(kind: kind, customID: customID,
                             placeholder: (object["placeholder"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                             options: options, minValues: minValues, maxValues: maxValues,
                             disabled: object["disabled"] as? Bool ?? false)
    }
}

/// One control a message carries under its body.
public enum MessageControl: Equatable, Sendable {
    case button(MessageButton)
    case select(MessageSelect)

    /// The text the control shows.
    public var title: String {
        switch self {
        case .button(let button): button.title
        case .select(let select): select.title
        }
    }

    public var isDisabled: Bool {
        switch self {
        case .button(let button): button.disabled
        case .select(let select): select.disabled
        }
    }

    /// The id a press posts back; nil for a link button.
    public var customID: String? {
        switch self {
        case .button(let button): button.customID
        case .select(let select): select.customID
        }
    }

    /// The interaction a press posts, or nil when the control cannot send one: a link
    /// button, a disabled control, or a select whose values fall outside its bounds.
    public func interaction(message: Message, values: [String] = []) -> ComponentInteraction? {
        guard !isDisabled, let customID else { return nil }
        switch self {
        case .button:
            return ComponentInteraction(message: message, customID: customID, componentType: 2)
        case .select(let select):
            guard values.count >= select.minValues, values.count <= select.maxValues else { return nil }
            return ComponentInteraction(message: message, customID: customID, values: values,
                                        componentType: select.kind.rawValue)
        }
    }
}

/// One action row: buttons side by side, or a single select.
public struct MessageActionRow: Identifiable, Equatable, Sendable {
    public var id: Int
    public var controls: [MessageControl]

    public init(id: Int, controls: [MessageControl]) {
        self.id = id; self.controls = controls
    }

    /// The row's select, when it holds one.
    public var select: MessageSelect? {
        for control in controls { if case .select(let select) = control { return select } }
        return nil
    }

    public var buttons: [MessageButton] {
        controls.compactMap { control in
            if case .button(let button) = control { return button }
            return nil
        }
    }
}

/// The action rows a message carries, parsed from the raw `components` payload. `Message`
/// does not carry that payload yet, so a row view takes the parsed value as a parameter.
public struct MessageComponents: Equatable, Sendable {
    public var rows: [MessageActionRow]

    public init(rows: [MessageActionRow] = []) { self.rows = rows }

    public static let none = MessageComponents()

    public var isEmpty: Bool { rows.isEmpty }

    public static func parse(_ raw: String) -> MessageComponents {
        guard let data = raw.data(using: .utf8) else { return .none }
        return parse(data)
    }

    /// Parses the raw `components` array. A component this build cannot read is dropped on
    /// its own, so one malformed control never hides its siblings.
    public static func parse(_ data: Data) -> MessageComponents {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [Any] else { return .none }
        var rows: [MessageActionRow] = []
        for value in root {
            guard let row = value as? [String: Any], row["type"] as? Int == 1,
                  let children = row["components"] as? [Any] else { continue }
            let controls = children.compactMap(control)
            guard !controls.isEmpty else { continue }
            rows.append(MessageActionRow(id: rows.count, controls: controls))
        }
        return MessageComponents(rows: rows)
    }

    private static func control(_ value: Any) -> MessageControl? {
        guard let object = value as? [String: Any], let type = object["type"] as? Int else { return nil }
        if type == 2 { return MessageButton.parse(object).map(MessageControl.button) }
        return MessageSelect.parse(object).map(MessageControl.select)
    }

    /// Builds the action rows from the flat component tree the core projects. A top-level
    /// row is a node with no parent and type 1; its children are the nodes whose `parent`
    /// is that row's index. A node this build cannot read is dropped on its own.
    public static func from(_ components: [MessageComponent]) -> MessageComponents {
        var rows: [MessageActionRow] = []
        for (index, node) in components.enumerated() where node.parent == nil && node.kind == 1 {
            let controls = components.compactMap { child -> MessageControl? in
                guard child.parent == index, !child.isAccessory else { return nil }
                return control(child)
            }
            guard !controls.isEmpty else { continue }
            rows.append(MessageActionRow(id: rows.count, controls: controls))
        }
        return MessageComponents(rows: rows)
    }

    /// One control from a projected node, or nil for a node that is not a button or a
    /// select, or one that carries nothing to press.
    static func control(_ node: MessageComponent) -> MessageControl? {
        switch node.kind {
        case 2:
            guard let style = MessageButton.Style(rawValue: node.style) else { return nil }
            let label = node.label ?? ""
            guard !label.isEmpty || node.emoji != nil else { return nil }
            if style == .link {
                guard node.customID == nil, let url = node.url, url.scheme != nil else { return nil }
                return .button(MessageButton(style: style, label: label, emoji: node.emoji,
                                             disabled: node.disabled, url: url))
            }
            guard node.url == nil, let customID = node.customID, !customID.isEmpty else { return nil }
            return .button(MessageButton(style: style, label: label, emoji: node.emoji,
                                         disabled: node.disabled, customID: customID))
        case 3, 5, 6, 7, 8:
            guard let kind = MessageSelect.Kind(rawValue: node.kind),
                  let customID = node.customID else { return nil }
            let maxValues = max(1, node.maxValues ?? 1)
            let minValues = min(max(0, node.minValues ?? 1), maxValues)
            return .select(MessageSelect(kind: kind, customID: customID, placeholder: node.placeholder,
                                         options: node.options, minValues: minValues,
                                         maxValues: maxValues, disabled: node.disabled))
        default:
            return nil
        }
    }
}

/// The guild-scoped choices a select menu resolves from. Discord sends no options for the
/// user, role, mentionable and channel kinds, so the client builds them from the guild it
/// already has loaded.
public struct MessageSelectOptions: Equatable, Sendable {
    public var members: [MessageSelectOption]
    public var roles: [MessageSelectOption]
    public var channels: [MessageSelectOption]

    public init(members: [MessageSelectOption] = [], roles: [MessageSelectOption] = [],
                channels: [MessageSelectOption] = []) {
        self.members = members; self.roles = roles; self.channels = channels
    }

    public static let none = MessageSelectOptions()

    public var isEmpty: Bool { members.isEmpty && roles.isEmpty && channels.isEmpty }

    /// The choices one select offers, or nil when the kind carries its own options or this
    /// build has nothing to offer for it.
    public func options(for select: MessageSelect) -> [MessageSelectOption]? {
        let resolved: [MessageSelectOption]
        switch select.kind {
        case .string: return nil
        case .user: resolved = members
        case .role: resolved = roles
        case .mentionable: resolved = members + roles
        case .channel: resolved = channels
        }
        return resolved.isEmpty ? nil : resolved
    }
}

/// One press or pick on a message's component, as `POST /interactions` expects it.
public struct ComponentInteraction: Equatable, Sendable {
    /// The Discord application that owns the interactive message.
    public var applicationID: Snowflake
    public var channel: Snowflake
    public var guild: Snowflake?
    public var message: Snowflake
    public var customID: String
    public var values: [String]
    /// Discord's component type the press came from: 2 for a button, 3/5/6/7/8 for a
    /// select. The submit route needs it, and the control knows it.
    public var componentType: Int

    public init(applicationID: Snowflake, channel: Snowflake, guild: Snowflake? = nil,
                message: Snowflake, customID: String, values: [String] = [],
                componentType: Int = 2) {
        self.applicationID = applicationID; self.channel = channel; self.guild = guild
        self.message = message; self.customID = customID; self.values = values
        self.componentType = componentType
    }

    /// The interaction a press on `message` posts, or nil when the message cannot carry one.
    public init?(message: Message, customID: String, values: [String] = [], componentType: Int = 2) {
        guard let applicationID = message.interactionApplicationID, applicationID != 0, message.channelID != 0, message.id != 0, !customID.isEmpty else { return nil }
        self.init(applicationID: applicationID, channel: message.channelID, guild: message.guildID,
                  message: message.id, customID: customID, values: values, componentType: componentType)
    }
}
