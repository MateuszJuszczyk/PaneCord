import Foundation

// The plugin API. A plugin is a set of optional hooks the app calls at fixed points:
// before a message is sent or edited, when a message is drawn, when the emoji picker
// decides what can be chosen, and when a feature asks whether a capability is unlocked.
// Built-in plugins are Swift types (`PaneCordPlugin`); user plugins are JavaScript files
// wrapped in `JavaScriptPlugin`. See docs/plugins.md.

/// One stored setting value. Plugins see settings through `PluginRuntime`.
public enum PluginValue: Hashable, Sendable, Codable {
    case bool(Bool)
    case int(Int)
    case string(String)

    public var boolValue: Bool? { if case .bool(let value) = self { value } else { nil } }
    public var intValue: Int? { if case .int(let value) = self { value } else { nil } }
    public var stringValue: String? { if case .string(let value) = self { value } else { nil } }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Int.self) { self = .int(value) }
        else { self = .string(try container.decode(String.self)) }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        }
    }
}

/// One entry of a plugin's settings schema. The Plugins pane builds its form from this.
public struct PluginSetting: Hashable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable {
        case bool
        case int(range: ClosedRange<Int>)
        /// A fixed list of values, each with its label.
        case choice([Option])
        case string
    }

    public struct Option: Hashable, Sendable {
        public var value: PluginValue
        public var label: String
        public init(value: PluginValue, label: String) { self.value = value; self.label = label }
    }

    public var key: String
    public var title: String
    public var detail: String
    public var kind: Kind
    public var defaultValue: PluginValue
    public var id: String { key }

    public init(key: String, title: String, detail: String = "", kind: Kind, defaultValue: PluginValue) {
        self.key = key; self.title = title; self.detail = detail; self.kind = kind; self.defaultValue = defaultValue
    }

    /// Clamps or rejects a value so a stored or scripted value can never leave the schema.
    public func validated(_ value: PluginValue) -> PluginValue? {
        switch (kind, value) {
        case (.bool, .bool): return value
        case (.int(let range), .int(let number)): return .int(min(max(number, range.lowerBound), range.upperBound))
        case (.choice(let options), _): return options.contains { $0.value == value } ? value : nil
        case (.string, .string(let text)): return .string(String(text.prefix(500)))
        default: return nil
        }
    }
}

/// What the Plugins pane shows about a plugin and what the host needs to run it.
public struct PluginManifest: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var summary: String
    public var author: String
    public var version: String
    public var settings: [PluginSetting]
    /// When set, enabling the plugin first shows this warning with Continue and Cancel.
    public var enableWarning: PluginConfirmation?
    public var isBuiltIn: Bool

    public init(id: String, name: String, summary: String, author: String, version: String,
                settings: [PluginSetting] = [], enableWarning: PluginConfirmation? = nil, isBuiltIn: Bool = false) {
        self.id = id; self.name = name; self.summary = summary; self.author = author; self.version = version
        self.settings = settings; self.enableWarning = enableWarning; self.isBuiltIn = isBuiltIn
    }

    /// Identifiers are folder names and defaults keys, so they stay short and plain.
    public static func isValidID(_ id: String) -> Bool {
        id.range(of: #"^[a-z0-9][a-z0-9._-]{0,63}$"#, options: .regularExpression) != nil
    }
}

/// An alert a hook asks the user to confirm before the action goes ahead.
public struct PluginConfirmation: Hashable, Sendable {
    public var title: String
    public var message: String
    public var confirmTitle: String
    /// A bool setting of the asking plugin that "Don't ask again" turns on. Nil hides the
    /// checkbox.
    public var suppressionSetting: String?

    public init(title: String, message: String, confirmTitle: String, suppressionSetting: String? = nil) {
        self.title = title; self.message = message; self.confirmTitle = confirmTitle; self.suppressionSetting = suppressionSetting
    }
}

/// What a send or edit hook decided.
public enum PluginHookOutcome: Hashable, Sendable {
    /// Go ahead with the (possibly rewritten) message.
    case proceed
    /// Stop. A non-nil reason is shown to the user.
    case cancel(reason: String?)
    /// Ask first; going ahead keeps the rewrite, declining cancels the message.
    case confirm(PluginConfirmation)
}

/// A `/name` a plugin answers itself. Typed in the composer and sent with Return, it never
/// reaches Discord as a message unless the plugin's reply says so.
public struct PluginCommand: Hashable, Sendable {
    public var name: String
    public var summary: String
    public init(name: String, summary: String = "") { self.name = name; self.summary = summary }

    public static func isValidName(_ name: String) -> Bool {
        name.range(of: #"^[a-z0-9][a-z0-9_-]{0,31}$"#, options: .regularExpression) != nil
    }
}

/// What a plugin command did.
public enum PluginCommandResult: Hashable, Sendable {
    /// Send this text as the message instead of the command.
    case send(String)
    /// The command is done and sends nothing. A non-nil notice is shown to the user.
    case handled(notice: String?)
}

/// A message on its way to Discord. Hooks may rewrite every field.
public struct OutgoingMessage: Hashable, Sendable {
    public var content: String
    public var stickerIDs: [Snowflake]
    public var attachments: [MessageUpload]

    public init(content: String, stickerIDs: [Snowflake] = [], attachments: [MessageUpload] = []) {
        self.content = content; self.stickerIDs = stickerIDs; self.attachments = attachments
    }
}

/// A custom emoji whose origin is known, because a picker or the account loaded it.
public struct KnownEmoji: Hashable, Sendable {
    public var emoji: CustomEmoji
    public var guildID: Snowflake
    public init(emoji: CustomEmoji, guildID: Snowflake) { self.emoji = emoji; self.guildID = guildID }
}

/// A sticker whose origin is known. A nil guild means a standard pack sticker, which any
/// account may send.
public struct KnownSticker: Hashable, Sendable {
    public var sticker: Sticker
    public var guildID: Snowflake?
    public init(sticker: Sticker, guildID: Snowflake?) { self.sticker = sticker; self.guildID = guildID }
}

/// The permissions a hook may need. A direct message grants all of them.
public struct PluginPermissions: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let embedLinks = PluginPermissions(rawValue: 1 << 0)
    public static let attachFiles = PluginPermissions(rawValue: 1 << 1)
    public static let useExternalEmojis = PluginPermissions(rawValue: 1 << 2)
    public static let useExternalStickers = PluginPermissions(rawValue: 1 << 3)
    public static let all: PluginPermissions = [.embedLinks, .attachFiles, .useExternalEmojis, .useExternalStickers]
}

/// Where a message is going, and what the account may do there.
public struct PluginChannelContext: Sendable {
    public var channelID: Snowflake
    /// Nil in a direct or group message.
    public var guildID: Snowflake?
    /// Discord's `premium_type`: 0 none, 1 Nitro Classic, 2 Nitro, 3 Nitro Basic.
    public var premiumType: Int
    public var permissions: PluginPermissions
    /// Emoji and stickers whose origin guild is known, by id.
    public var emoji: [Snowflake: KnownEmoji]
    public var stickers: [Snowflake: KnownSticker]

    public init(channelID: Snowflake, guildID: Snowflake?, premiumType: Int, permissions: PluginPermissions,
                emoji: [Snowflake: KnownEmoji] = [:], stickers: [Snowflake: KnownSticker] = [:]) {
        self.channelID = channelID; self.guildID = guildID; self.premiumType = premiumType
        self.permissions = guildID == nil ? .all : permissions
        self.emoji = emoji; self.stickers = stickers
    }

    public var isPrivate: Bool { guildID == nil }
}

/// What a plugin can unlock in other features.
public struct PluginCapabilities: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    /// Offer the high screen-share presets without a Nitro check.
    public static let unlockStreamQuality = PluginCapabilities(rawValue: 1 << 0)
    /// Let the emoji picker browse other servers' emoji and stickers.
    public static let pickAnyEmoji = PluginCapabilities(rawValue: 1 << 1)
}

/// A plugin's handle on the host: its settings and a log. Valid while the plugin runs.
@MainActor
public final class PluginRuntime {
    public let pluginID: String
    private weak var host: PluginHost?

    init(pluginID: String, host: PluginHost) { self.pluginID = pluginID; self.host = host }

    public func value(_ key: String) -> PluginValue? { host?.settingValue(pluginID: pluginID, key: key) }
    public func bool(_ key: String) -> Bool { value(key)?.boolValue ?? false }
    public func int(_ key: String) -> Int { value(key)?.intValue ?? 0 }
    public func string(_ key: String) -> String { value(key)?.stringValue ?? "" }
    public func set(_ key: String, _ value: PluginValue) { host?.setSetting(pluginID: pluginID, key: key, value: value) }
    public func log(_ message: String) { host?.log(pluginID: pluginID, message) }
}

/// A plugin. Every hook has a default that does nothing, so a plugin implements only what
/// it needs. Hooks run on the main actor and must return quickly; `willSend` may suspend
/// for work such as converting an attachment.
@MainActor
public protocol PaneCordPlugin: AnyObject {
    var manifest: PluginManifest { get }
    var capabilities: PluginCapabilities { get }
    /// The `/commands` this plugin answers while enabled.
    var commands: [PluginCommand] { get }

    /// Called when the plugin is enabled, and again after a reload.
    func start(runtime: PluginRuntime)
    /// Called when the plugin is disabled or the host reloads.
    func stop()
    /// Called after one of the plugin's settings changed.
    func settingsDidChange()
    /// Called after the interface language changed. A manifest holds finished texts.
    func languageChanged()

    /// Runs a command listed in `commands`. `arguments` is the text after the name.
    func runCommand(_ name: String, arguments: String, in channel: PluginChannelContext) async -> PluginCommandResult

    /// Rewrite a message before it is sent. Content, sticker ids and attachments may all
    /// change; an empty result is not sent.
    func willSend(_ message: inout OutgoingMessage, in channel: PluginChannelContext) async -> PluginHookOutcome
    /// Rewrite the new text of an edited message.
    func willEdit(_ content: inout String, in channel: PluginChannelContext) async -> PluginHookOutcome
    /// Rewrite a message for drawing only; the stored message is never changed. Returns
    /// true when it changed something. Called often, so it must be cheap and pure.
    func transformForDisplay(_ message: inout Message, known: PluginKnownMedia) -> Bool
    /// Rewrite a profile for drawing only, such as its theme colours.
    func transformProfile(_ profile: inout UserProfile) -> Bool
    /// Whether the picker may offer an emoji the account cannot normally send.
    func allowsPicking(_ emoji: CustomEmoji) -> Bool
    /// Whether the picker may offer a sticker the account cannot normally send.
    func allowsPicking(_ sticker: Sticker) -> Bool
}

/// Read-only lookups the display hook may use.
public struct PluginKnownMedia: Sendable {
    public var emoji: [Snowflake: KnownEmoji]
    public var stickers: [Snowflake: KnownSticker]
    public init(emoji: [Snowflake: KnownEmoji] = [:], stickers: [Snowflake: KnownSticker] = [:]) {
        self.emoji = emoji; self.stickers = stickers
    }
}

public extension PaneCordPlugin {
    var capabilities: PluginCapabilities { [] }
    var commands: [PluginCommand] { [] }
    func runCommand(_ name: String, arguments: String, in channel: PluginChannelContext) async -> PluginCommandResult { .handled(notice: nil) }
    func start(runtime: PluginRuntime) {}
    func stop() {}
    func settingsDidChange() {}
    func languageChanged() {}
    func willSend(_ message: inout OutgoingMessage, in channel: PluginChannelContext) async -> PluginHookOutcome { .proceed }
    func willEdit(_ content: inout String, in channel: PluginChannelContext) async -> PluginHookOutcome { .proceed }
    func transformForDisplay(_ message: inout Message, known: PluginKnownMedia) -> Bool { false }
    func transformProfile(_ profile: inout UserProfile) -> Bool { false }
    func allowsPicking(_ emoji: CustomEmoji) -> Bool { false }
    func allowsPicking(_ sticker: Sticker) -> Bool { false }
}
