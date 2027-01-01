import AppKit
import Foundation
import Observation
import os

/// Emoji and stickers whose origin guild the app has seen, so a hook can tell a server's
/// own emoji from one borrowed from elsewhere. Filled by the emoji picker and composer
/// autocomplete as they load each guild's list.
@MainActor
final class PluginMediaIndex {
    private(set) var emoji: [Snowflake: KnownEmoji] = [:]
    private(set) var stickers: [Snowflake: KnownSticker] = [:]
    /// Least-recently-used order per kind, oldest first. The index is fed by every
    /// guild list the picker loads, so without a cap it grows for the life of the app.
    private var emojiOrder: [Snowflake] = []
    private var stickerOrder: [Snowflake] = []
    static let cap = 5_000

    func record(guild: Snowflake, emojis: [CustomEmoji]) {
        for item in emojis {
            emoji[item.id] = KnownEmoji(emoji: item, guildID: guild)
            touch(item.id, order: &emojiOrder)
        }
        evict(&emojiOrder, from: &emoji)
    }

    /// A nil guild records standard pack stickers.
    func record(guild: Snowflake?, stickers list: [Sticker]) {
        for item in list {
            stickers[item.id] = KnownSticker(sticker: item, guildID: guild)
            touch(item.id, order: &stickerOrder)
        }
        evict(&stickerOrder, from: &stickers)
    }

    private func touch(_ id: Snowflake, order: inout [Snowflake]) {
        if let index = order.firstIndex(of: id) { order.remove(at: index) }
        order.append(id)
    }

    private func evict<Value>(_ order: inout [Snowflake], from dict: inout [Snowflake: Value]) {
        while dict.count > Self.cap, let oldest = order.first {
            order.removeFirst()
            dict.removeValue(forKey: oldest)
        }
    }

    /// Drops every entry from guilds the account has left. Standard pack stickers
    /// (nil guild) belong to no guild and are kept.
    func retainGuilds(_ guilds: Set<Snowflake>) {
        emoji = emoji.filter { guilds.contains($0.value.guildID) }
        stickers = stickers.filter { entry in
            guard let guild = entry.value.guildID else { return true }
            return guilds.contains(guild)
        }
        emojiOrder.removeAll { emoji[$0] == nil }
        stickerOrder.removeAll { stickers[$0] == nil }
    }

    var snapshot: PluginKnownMedia { PluginKnownMedia(emoji: emoji, stickers: stickers) }

    func clear() {
        emoji = [:]; stickers = [:]
        emojiOrder = []; stickerOrder = []
    }
}

/// Loads, runs and persists plugins. Every hook call goes through here, so a plugin that
/// keeps failing is switched off in one place.
@MainActor @Observable
public final class PluginHost {
    /// Registers only the built-ins until the app calls `reload()` at launch, so tests that
    /// touch it never read the user's plugins folder.
    public static let shared = PluginHost(scansDirectory: false)

    /// One row of the Plugins pane: a loaded plugin, or a folder that failed to load.
    public struct Entry: Identifiable, Hashable {
        public var id: String
        public var manifest: PluginManifest?
        public var folder: URL?
        public var error: String?
    }

    public private(set) var entries: [Entry] = []
    public private(set) var enabledIDs: Set<String> = []
    /// Bumped when anything that changes how messages are drawn changes, so rows re-measure.
    public private(set) var displayRevision = 0
    /// Messages whose display transform landed after the row was already drawn (a JS
    /// `renderContent` result computed off-main). The list view reloads just those rows;
    /// see `consumeLandedDisplayMessages(_:)`.
    public private(set) var landedDisplayMessageIDs: Set<Snowflake> = []
    /// Bumped as each transform lands, so anything reading the landed set re-evaluates.
    public private(set) var displayLandingRevision = 0
    /// Bumped on every settings write, so the settings form re-reads its values.
    public private(set) var settingsRevision = 0

    @ObservationIgnored private var plugins: [String: any PaneCordPlugin] = [:]
    @ObservationIgnored private var runtimes: [String: PluginRuntime] = [:]
    @ObservationIgnored private var failures: [String: Int] = [:]
    @ObservationIgnored private var displayCache = DisplayCache()
    @ObservationIgnored let media = PluginMediaIndex()
    @ObservationIgnored private let store: PluginSettingsStore
    @ObservationIgnored private let builtIns: @MainActor () -> [any PaneCordPlugin]
    @ObservationIgnored public let pluginsDirectory: URL?
    @ObservationIgnored private let logger = Logger(subsystem: "app.panecord", category: "plugins")
    @ObservationIgnored private var logWindows: [String: (start: Date, count: Int)] = [:]
    @ObservationIgnored private var droppedLogCount = 0
    /// Plugin log lines dropped by the rate limit, for tests and diagnostics.
    var pluginLogDroppedCount: Int { droppedLogCount }
    @ObservationIgnored private var enableCycles: [String: Int] = [:]
    /// Shows a confirmation and reports whether to go ahead and whether "Don't ask again"
    /// was ticked. Tests replace it.
    @ObservationIgnored var confirm: @MainActor (PluginConfirmation) async -> (accepted: Bool, suppress: Bool) = PluginAlerts.confirm
    /// Tells the user why a hook stopped a message. Tests replace it.
    @ObservationIgnored var notify: @MainActor (_ title: String, _ message: String) -> Void = PluginAlerts.notify
    /// Consecutive failures after which a plugin is switched off.
    static let failureLimit = 3
    /// Plugin log lines allowed per plugin per minute. A chatty script must not flood
    /// the unified log (and its message text is private besides the plugin id).
    static let logRateLimit = 60
    static let logWindowSeconds: TimeInterval = 60
    /// Automatic disables (failures or the watchdog) after which re-enabling a plugin
    /// is refused until the app relaunches. Switching a plugin off by hand never counts.
    static let maxEnableCycles = 5

    init(defaults: UserDefaults = .standard,
         directory: URL? = PluginHost.defaultDirectory,
         builtIns: @escaping @MainActor () -> [any PaneCordPlugin] = PluginHost.builtInPlugins,
         scansDirectory: Bool = true) {
        self.store = PluginSettingsStore(defaults: defaults)
        self.pluginsDirectory = directory
        self.builtIns = builtIns
        load(scansDirectory: scansDirectory)
    }

    /// `~/Library/Application Support/PaneCord/Plugins`.
    public nonisolated static var defaultDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("PaneCord", isDirectory: true)
            .appendingPathComponent("Plugins", isDirectory: true)
    }

    /// Every plugin compiled into the app, in the order their hooks run.
    /// The built-ins' ids, readable off the main actor (a scanned plugin may not reuse one).
    nonisolated static let builtInPluginIDs: Set<String> = [FakeNitroPlugin.id, FakeProfileThemesPlugin.id]
    static func builtInPlugins() -> [any PaneCordPlugin] {
        [FakeNitroPlugin(), FakeProfileThemesPlugin()]
    }

    // MARK: Lifecycle

    /// Stops everything, re-reads the built-ins and the plugins folder, and starts the
    /// enabled plugins again.
    public func reload() { load(scansDirectory: true) }

    @ObservationIgnored private var userPluginsLoaded = false

    /// Launch path: scans the plugins folder and parses manifests off the main actor,
    /// then adds the user plugins beside the already registered built-ins (which keep
    /// running) and starts the enabled ones. Runs once; `reload()` is the manual rescan.
    public func loadUserPluginsIfNeeded() async {
        guard !userPluginsLoaded else { return }
        userPluginsLoaded = true
        guard let directory = pluginsDirectory else { return }
        let scanned = await Task.detached(priority: .utility) { () -> [(URL, Result<JavaScriptPlugin.Scanned, Error>)] in
            Self.scriptFolders(in: directory).map { folder in (folder, Result { try JavaScriptPlugin.scan(folder: folder) }) }
        }.value
        guard !scanned.isEmpty else { return }
        var rows = entries
        var added: [String] = []
        for (folder, result) in scanned {
            let fallbackID = folder.lastPathComponent
            switch result {
            case .success(let found):
                let id = found.manifest.id
                guard plugins[id] == nil else {
                    rows.append(Entry(id: "\(fallbackID)#duplicate", folder: folder,
                                      error: LocalizedString.string("plugins.error.duplicate", id)))
                    continue
                }
                plugins[id] = JavaScriptPlugin(scanned: found, host: self)
                rows.append(Entry(id: id, manifest: found.manifest, folder: folder))
                added.append(id)
            case .failure(let error):
                rows.append(Entry(id: "\(fallbackID)#error", folder: folder, error: Self.describe(error)))
            }
        }
        entries = rows
        let enabled = added.filter { store.isEnabled($0) }
        guard !enabled.isEmpty else { return }
        enabledIDs.formUnion(enabled)
        for id in enabled { start(id) }
        invalidateDisplay()
    }

    private func load(scansDirectory: Bool) {
        for id in enabledIDs { plugins[id]?.stop() }
        plugins = [:]
        runtimes = [:]
        failures = [:]
        var rows: [Entry] = []
        for plugin in builtIns() {
            plugins[plugin.manifest.id] = plugin
            rows.append(Entry(id: plugin.manifest.id, manifest: plugin.manifest))
        }
        for folder in scansDirectory ? scriptFolders() : [] {
            let fallbackID = folder.lastPathComponent
            do {
                let plugin = try JavaScriptPlugin.load(folder: folder, host: self)
                let id = plugin.manifest.id
                guard plugins[id] == nil else {
                    rows.append(Entry(id: "\(fallbackID)#duplicate", folder: folder,
                                      error: LocalizedString.string("plugins.error.duplicate", id)))
                    continue
                }
                plugins[id] = plugin
                rows.append(Entry(id: id, manifest: plugin.manifest, folder: folder))
            } catch {
                rows.append(Entry(id: "\(fallbackID)#error", folder: folder, error: Self.describe(error)))
            }
        }
        entries = rows
        enabledIDs = Set(rows.compactMap { $0.manifest == nil ? nil : $0.id }.filter { store.isEnabled($0) })
        for id in orderedEnabledIDs { start(id) }
        invalidateDisplay()
    }

    private func scriptFolders() -> [URL] {
        guard let directory = pluginsDirectory else { return [] }
        return Self.scriptFolders(in: directory)
    }

    nonisolated private static func scriptFolders(in directory: URL) -> [URL] {
        guard let items = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey],
                                                                         options: [.skipsHiddenFiles]) else { return [] }
        return items.filter { url in
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
            // A symlinked folder would let a plugin run code from outside the plugins
            // directory, so it is skipped outright.
            return values.isDirectory == true && values.isSymbolicLink != true
        }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Creates the plugins folder when missing and returns it.
    @discardableResult
    public func ensureDirectory() -> URL? {
        guard let directory = pluginsDirectory else { return nil }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    // Keep the startup queue and VM budget across rescans and account changes.
    @ObservationIgnored private var engineStarts: [String: EngineStarts] = [:]

    func starts(for id: String) -> EngineStarts {
        if let existing = engineStarts[id] { return existing }
        let starts = EngineStarts()
        engineStarts[id] = starts
        return starts
    }

    func script(_ id: String) -> JavaScriptPlugin? { plugins[id] as? JavaScriptPlugin }

    private func start(_ id: String) {
        guard let plugin = plugins[id] else { return }
        if scriptsSuspended, plugin is JavaScriptPlugin {
            suspendedScripts.insert(id)
            return
        }
        let runtime = PluginRuntime(pluginID: id, host: self)
        runtimes[id] = runtime
        plugin.start(runtime: runtime)
    }

    /// Enabled plugins in registry order, which is the order their hooks run.
    private var orderedEnabledIDs: [String] {
        entries.compactMap { entry in entry.manifest != nil && enabledIDs.contains(entry.id) ? entry.id : nil }
    }

    private var activePlugins: [(id: String, plugin: any PaneCordPlugin)] {
        orderedEnabledIDs.filter { !suspendedScripts.contains($0) }.compactMap { id in plugins[id].map { (id, $0) } }
    }

    public func isEnabled(_ id: String) -> Bool { enabledIDs.contains(id) }
    public var hasActivePlugins: Bool { !enabledIDs.isEmpty }

    /// Turns a plugin on, first showing its warning once if it has one. Returns whether
    /// the plugin ended up enabled.
    @discardableResult
    public func requestEnable(_ id: String) async -> Bool {
        guard let manifest = plugins[id]?.manifest else { return false }
        if let warning = manifest.enableWarning, !store.hasAcknowledgedWarning(id) {
            guard await confirm(warning).accepted else { return false }
            store.acknowledgeWarning(id)
        }
        setEnabled(id, true)
        return true
    }

    /// Switches a plugin without any warning. Use `requestEnable` for user actions.
    public func setEnabled(_ id: String, _ enabled: Bool) {
        guard plugins[id] != nil, enabledIDs.contains(id) != enabled else { return }
        if enabled {
            guard (enableCycles[id] ?? 0) < Self.maxEnableCycles else {
                setError(id, LocalizedString.string("plugins.error.tooManyReenables"))
                return
            }
        }
        store.setEnabled(id, enabled)
        if enabled {
            enabledIDs.insert(id)
            failures[id] = 0
            clearError(id)
            start(id)
        } else {
            enabledIDs.remove(id)
            plugins[id]?.stop()
            runtimes[id] = nil
        }
        invalidateDisplay()
    }

    // MARK: Settings

    func manifest(_ id: String) -> PluginManifest? { plugins[id]?.manifest }

    public func settingValue(pluginID: String, key: String) -> PluginValue? {
        guard let setting = manifest(pluginID)?.settings.first(where: { $0.key == key }) else { return nil }
        if let stored = store.values(pluginID)[key], let valid = setting.validated(stored) { return valid }
        return setting.defaultValue
    }

    /// Every setting of a plugin with defaults filled in.
    public func settingValues(pluginID: String) -> [String: PluginValue] {
        guard let manifest = manifest(pluginID) else { return [:] }
        var values: [String: PluginValue] = [:]
        for setting in manifest.settings { values[setting.key] = settingValue(pluginID: pluginID, key: setting.key) }
        return values
    }

    /// Stores one setting. A value outside the schema is ignored.
    public func setSetting(pluginID: String, key: String, value: PluginValue) {
        guard let setting = manifest(pluginID)?.settings.first(where: { $0.key == key }),
              let valid = setting.validated(value) else { return }
        var values = store.values(pluginID)
        guard values[key] != valid else { return }
        values[key] = valid == setting.defaultValue ? nil : valid
        store.setValues(pluginID, values)
        settingsRevision += 1
        plugins[pluginID]?.settingsDidChange()
        invalidateDisplay()
    }

    public func resetSettings(pluginID: String) {
        store.setValues(pluginID, [:])
        settingsRevision += 1
        plugins[pluginID]?.settingsDidChange()
        invalidateDisplay()
    }

    func log(pluginID: String, _ message: String) {
        let now = Date()
        var window = logWindows[pluginID] ?? (now, 0)
        if now.timeIntervalSince(window.start) >= Self.logWindowSeconds { window = (now, 0) }
        window.count += 1
        logWindows[pluginID] = window
        guard window.count <= Self.logRateLimit else {
            droppedLogCount += 1
            return
        }
        // The plugin id is public; what the script logged is its business, so the
        // message itself is private in the unified log.
        logger.info("[\(pluginID, privacy: .public)] \(message, privacy: .private)")
    }

    // MARK: Failures

    /// Records a failed hook call. A plugin that hangs is switched off at once; one that
    /// throws is switched off after `failureLimit` failures in a row.
    func reportFailure(pluginID: String, message: String, fatal: Bool = false) {
        logger.error("[\(pluginID, privacy: .public)] \(message, privacy: .private)")
        let count = (failures[pluginID] ?? 0) + 1
        failures[pluginID] = count
        setError(pluginID, message)
        if fatal || count >= Self.failureLimit {
            if enabledIDs.contains(pluginID) { enableCycles[pluginID, default: 0] += 1 }
            setEnabled(pluginID, false)
            setError(pluginID, LocalizedString.string("plugins.error.disabledAfterFailures", message))
        }
    }

    func reportSuccess(pluginID: String) {
        guard failures[pluginID, default: 0] > 0 else { return }
        failures[pluginID] = 0
    }

    private func setError(_ id: String, _ message: String?) {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].error != message else { return }
        entries[index].error = message
    }

    private func clearError(_ id: String) { setError(id, nil) }

    private static func describe(_ error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }

    // MARK: Hooks

    /// Runs every enabled plugin's send hook in order. Returns nil when a plugin cancelled
    /// the message or the user declined a confirmation; the reason has been shown already.
    public func prepareSend(_ message: OutgoingMessage, context: PluginChannelContext) async -> OutgoingMessage? {
        let generation = accountGeneration
        var current = message
        if let handled = await runCommand(in: current, context: context) {
            guard let text = handled else { return nil }
            current.content = text
        }
        guard generation == accountGeneration else { return nil }
        for (id, plugin) in activePlugins {
            let outcome = await plugin.willSend(&current, in: context)
            guard generation == accountGeneration, await resolve(outcome, pluginID: id),
                  generation == accountGeneration else { return nil }
        }
        return current
    }

    /// A message that is `/name arguments` for a command an enabled plugin declares goes to
    /// that plugin. Outer nil: not a plugin command. Inner nil: handled, send nothing.
    private func runCommand(in message: OutgoingMessage, context: PluginChannelContext) async -> String?? {
        guard message.content.hasPrefix("/"), message.attachments.isEmpty, message.stickerIDs.isEmpty else { return nil }
        let body = message.content.dropFirst()
        let name = String(body.prefix { !$0.isWhitespace }).lowercased()
        guard let (id, plugin) = activePlugins.first(where: { $0.plugin.commands.contains { $0.name == name } }) else { return nil }
        let arguments = body.dropFirst(name.count).trimmingCharacters(in: .whitespacesAndNewlines)
        let generation = accountGeneration
        let result = await plugin.runCommand(name, arguments: arguments, in: context)
        guard generation == accountGeneration else { return .some(nil) }
        switch result {
        case .send(let text):
            return .some(text)
        case .handled(let notice):
            if let notice { notify(manifest(id)?.name ?? id, notice) }
            return .some(nil)
        }
    }

    /// Commands of every enabled plugin, for the composer and the docs.
    public var enabledCommands: [PluginCommand] { activePlugins.flatMap { $0.plugin.commands } }

    /// Runs every enabled plugin's edit hook in order. Returns nil when the edit is cancelled.
    public func prepareEdit(_ content: String, context: PluginChannelContext) async -> String? {
        let generation = accountGeneration
        var current = content
        for (id, plugin) in activePlugins {
            let outcome = await plugin.willEdit(&current, in: context)
            guard generation == accountGeneration, await resolve(outcome, pluginID: id),
                  generation == accountGeneration else { return nil }
        }
        return current
    }

    private func resolve(_ outcome: PluginHookOutcome, pluginID: String) async -> Bool {
        switch outcome {
        case .proceed:
            return true
        case .cancel(let reason):
            if let reason { notify(manifest(pluginID)?.name ?? pluginID, reason) }
            return false
        case .confirm(let confirmation):
            let answer = await confirm(confirmation)
            if answer.accepted, answer.suppress, let key = confirmation.suppressionSetting {
                setSetting(pluginID: pluginID, key: key, value: .bool(true))
            }
            return answer.accepted
        }
    }

    /// The message as enabled plugins want it drawn. The stored message is never changed.
    public func displayMessage(_ message: Message) -> Message {
        guard !enabledIDs.isEmpty, message.systemText == nil else { return message }
        let key = DisplayKey(message)
        if let hit = displayCache.value(key) { return hit ?? message }
        var current = message
        var changed = false
        let known = media.snapshot
        var pending = false
        for (_, plugin) in activePlugins {
            if plugin.transformForDisplay(&current, known: known) { changed = true }
            if (plugin as? JavaScriptPlugin)?.displayPending == true { pending = true }
        }
        // A pending row can be evicted before it runs. Let its next draw retry.
        if !pending { displayCache.store(key, changed ? current : nil) }
        return changed ? current : message
    }

    /// The profile as enabled plugins want it drawn.
    public func displayProfile(_ profile: UserProfile) -> UserProfile {
        guard !enabledIDs.isEmpty else { return profile }
        var current = profile
        for (_, plugin) in activePlugins { _ = plugin.transformProfile(&current) }
        return current
    }

    /// The built-ins name themselves, their settings and their notes on messages.
    func languageChanged() {
        for plugin in plugins.values { plugin.languageChanged() }
        for index in entries.indices {
            if let manifest = plugins[entries[index].id]?.manifest { entries[index].manifest = manifest }
        }
        invalidateDisplay()
    }

    func invalidateDisplay() {
        displayCache = DisplayCache()
        landedDisplayMessageIDs = []
        displayRevision += 1
    }

    /// A JS plugin's off-main transform for this message finished. Drops the row's cached
    /// (untransformed) entry so the next draw applies it, and records the landing so the
    /// list view reloads that one row and re-measures its height.
    func displayTransformLanded(messageID: Snowflake) {
        displayCache.remove(messageID: messageID)
        landedDisplayMessageIDs.insert(messageID)
        displayLandingRevision += 1
    }

    /// Drops landings the list view has just handled, so each is reloaded once.
    func consumeLandedDisplayMessages(_ ids: Set<Snowflake>) {
        guard !ids.isEmpty else { return }
        landedDisplayMessageIDs.subtract(ids)
    }

    /// Forgets everything learned from the departing account: the emoji/sticker guild
    /// index (filled from the picker) and the cached display transforms, which were
    /// computed against that account's media. Called on account teardown/switch.
    @ObservationIgnored private var accountGeneration = UUID()
    @ObservationIgnored private var scriptsSuspended = false
    @ObservationIgnored private var suspendedScripts: Set<String> = []

    public func clearAccountData() {
        accountGeneration = UUID()
        scriptsSuspended = true
        for (id, plugin) in activePlugins where plugin is JavaScriptPlugin {
            plugin.stop()
            runtimes[id] = nil
            suspendedScripts.insert(id)
        }
        media.clear()
        invalidateDisplay()
    }

    func resumeAccountScripts() {
        scriptsSuspended = false
        let pending = suspendedScripts
        suspendedScripts.removeAll()
        for id in orderedEnabledIDs where pending.contains(id) { start(id) }
    }

    /// Whether any enabled plugin lets the picker offer this emoji although the account
    /// cannot normally send it.
    public func allowsPicking(_ emoji: CustomEmoji) -> Bool {
        activePlugins.contains { $0.plugin.allowsPicking(emoji) }
    }

    public func allowsPicking(_ sticker: Sticker) -> Bool {
        activePlugins.contains { $0.plugin.allowsPicking(sticker) }
    }

    public func unlocks(_ capability: PluginCapabilities) -> Bool {
        activePlugins.contains { $0.plugin.capabilities.contains(capability) }
    }

    /// Read by `ScreenShareQualityPolicy.isUnlockedOverride`.
    public var isStreamQualityUnlocked: Bool { unlocks(.unlockStreamQuality) }
}

/// What a cached display transform depends on.
private struct DisplayKey: Hashable {
    var id: Snowflake
    var content: String
    var editedAt: Date?
    var embeds: Int
    var attachments: Int
    var stickers: Int
    var delivery: DeliveryState

    init(_ message: Message) {
        id = message.id; content = message.content; editedAt = message.editedAt
        embeds = message.embeds.count; attachments = message.attachments.count
        stickers = message.stickers.count; delivery = message.delivery
    }
}

/// Two generations, like the markdown cache: a full generation becomes the previous one.
private struct DisplayCache {
    /// On the heap, as a message is over a kilobyte and the table has room for one in every place,
    /// although most messages are drawn unchanged.
    private final class Changed {
        let message: Message
        init(_ message: Message) { self.message = message }
    }
    private var current: [DisplayKey: Changed?] = [:]
    private var previous: [DisplayKey: Changed?] = [:]
    private let limit = 1_000

    /// Outer nil: not cached. Inner nil: cached as unchanged.
    mutating func value(_ key: DisplayKey) -> Message??  {
        if let hit = current[key] { return .some(hit?.message) }
        guard let hit = previous[key] else { return nil }
        store(key, hit)
        return .some(hit?.message)
    }

    mutating func store(_ key: DisplayKey, _ value: Message?) { store(key, value.map(Changed.init)) }

    private mutating func store(_ key: DisplayKey, _ value: Changed?) {
        if current.count >= limit { previous = current; current = [:] }
        current[key] = .some(value)
    }

    mutating func remove(messageID: Snowflake) {
        current = current.filter { $0.key.id != messageID }
        previous = previous.filter { $0.key.id != messageID }
    }
}

/// Native alerts for plugin confirmations and cancellations.
@MainActor
enum PluginAlerts {
    static func confirm(_ confirmation: PluginConfirmation) async -> (accepted: Bool, suppress: Bool) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = confirmation.title
        alert.informativeText = confirmation.message
        alert.addButton(withTitle: confirmation.confirmTitle)
        alert.addButton(withTitle: LocalizedString.string("plugins.alert.cancel"))
        if confirmation.suppressionSetting != nil {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = LocalizedString.string("plugins.alert.dontAskAgain")
        }
        let response: NSApplication.ModalResponse
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            response = await alert.beginSheetModal(for: window)
        } else {
            response = alert.runModal()
        }
        return (response == .alertFirstButtonReturn, alert.suppressionButton?.state == .on)
    }

    static func notify(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: LocalizedString.string("plugins.alert.ok"))
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}
