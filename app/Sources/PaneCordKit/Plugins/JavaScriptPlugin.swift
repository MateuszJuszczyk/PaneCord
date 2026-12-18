import Darwin
import Foundation
import JavaScriptCore
import Synchronization

/// Why a script plugin failed to load or run.
public enum JavaScriptPluginError: LocalizedError, Equatable {
    case missingManifest
    case invalidManifest(String)
    case missingScript
    case scriptTooLarge
    case manifestTooLarge
    case reservedID(String)
    case scriptFailed(String)
    case timedOut

    public var errorDescription: String? {
        switch self {
        case .missingManifest: LocalizedString.string("plugins.error.missingManifest")
        case .invalidManifest(let detail): LocalizedString.string("plugins.error.invalidManifest", detail)
        case .missingScript: LocalizedString.string("plugins.error.missingScript")
        case .scriptTooLarge: LocalizedString.string("plugins.error.scriptTooLarge")
        case .manifestTooLarge: LocalizedString.string("plugins.error.manifestTooLarge")
        case .reservedID(let id): LocalizedString.string("plugins.error.reservedID", id)
        case .scriptFailed(let detail): LocalizedString.string("plugins.error.scriptFailed", detail)
        case .timedOut: LocalizedString.string("plugins.error.timedOut")
        }
    }
}

/// `manifest.json` of a script plugin. See docs/plugins.md.
struct ScriptManifest: Decodable {
    struct Setting: Decodable {
        struct Option: Decodable { var value: PluginValue; var label: String }
        var key: String
        var type: String
        var title: String?
        var description: String?
        var `default`: PluginValue?
        var min: Int?
        var max: Int?
        var options: [Option]?
    }

    var id: String
    var name: String
    var description: String?
    var author: String?
    var version: String?
    var settings: [Setting]?
    var commands: [Command]?

    struct Command: Decodable { var name: String; var description: String? }

    func pluginManifest() throws -> PluginManifest {
        guard PluginManifest.isValidID(id) else { throw JavaScriptPluginError.invalidManifest("id") }
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { throw JavaScriptPluginError.invalidManifest("name") }
        var seen: Set<String> = []
        let schema = try (settings ?? []).prefix(50).map { setting -> PluginSetting in
            guard !setting.key.isEmpty, seen.insert(setting.key).inserted else {
                throw JavaScriptPluginError.invalidManifest("settings.\(setting.key)")
            }
            let kind: PluginSetting.Kind
            let fallback: PluginValue
            switch setting.type {
            case "bool":
                kind = .bool; fallback = .bool(false)
            case "int":
                let low = setting.min ?? Int(Int32.min), high = max(setting.max ?? Int(Int32.max), low)
                kind = .int(range: low...high); fallback = .int(min(max(0, low), high))
            case "string":
                kind = .string; fallback = .string("")
            case "choice":
                let options = (setting.options ?? []).map { PluginSetting.Option(value: $0.value, label: $0.label) }
                guard let first = options.first else { throw JavaScriptPluginError.invalidManifest("settings.\(setting.key).options") }
                kind = .choice(options); fallback = first.value
            default:
                throw JavaScriptPluginError.invalidManifest("settings.\(setting.key).type")
            }
            var entry = PluginSetting(key: setting.key, title: setting.title ?? setting.key, detail: setting.description ?? "",
                                      kind: kind, defaultValue: fallback)
            if let value = setting.default.flatMap(entry.validated) { entry.defaultValue = value }
            return entry
        }
        return PluginManifest(id: id, name: name, summary: description ?? "", author: author ?? "",
                              version: version ?? "", settings: schema)
    }
}

/// A user plugin written in JavaScript: `manifest.json` plus `main.js` in its own folder.
///
/// The script runs in its own JavaScriptCore virtual machine on its own serial queue. It
/// sees only the globals JavaScriptCore defines and a `PaneCord` object with settings and
/// a log: there is no network, file, timer or process access. Every call is time-limited,
/// and an exception or timeout is reported to the host, which switches the plugin off when
/// it keeps failing.
@MainActor
final class JavaScriptPlugin: PaneCordPlugin {
    let manifest: PluginManifest
    let commands: [PluginCommand]
    let folder: URL
    /// `main.js` is read from disk when the engine is created, so a disabled plugin keeps
    /// no copy of its script in memory.
    private let sourceURL: URL
    /// Created on first enable, never at load: a disabled plugin's script must not run
    /// (top-level side effects included) just because its folder was scanned.
    private var engine: JavaScriptEngine?
    private var engineID = UUID()
    private var displayGeneration = UUID()
    private weak var host: PluginHost?
    /// Limits for one hook call. Display calls run while a row is drawn, so they get less.
    nonisolated static let hookTimeLimit: TimeInterval = 0.5
    nonisolated static let displayTimeLimit: TimeInterval = 0.1
    nonisolated static let scriptSizeLimit = 1_000_000
    /// `manifest.json` larger than this is refused before it is parsed.
    nonisolated static let manifestSizeLimit = 256 * 1024
    /// Heap size of a plugin's own VM past which the watchdog disables the plugin
    /// after a hook call. Display hooks get the same budget: they run per message drawn.
    nonisolated static let memoryBudget: UInt64 = 128 * 1024 * 1024
    private var startup: Task<Void, Never>?

    private init(manifest: PluginManifest, commands: [PluginCommand], folder: URL, sourceURL: URL, host: PluginHost) {
        self.manifest = manifest; self.commands = commands; self.folder = folder
        self.sourceURL = sourceURL; self.host = host
    }

    /// What a folder scan found: everything `load` validates, with no script text kept.
    struct Scanned: Sendable {
        let manifest: PluginManifest
        let commands: [PluginCommand]
        let folder: URL
        let scriptURL: URL
    }

    convenience init(scanned: Scanned, host: PluginHost) {
        self.init(manifest: scanned.manifest, commands: scanned.commands, folder: scanned.folder, sourceURL: scanned.scriptURL, host: host)
    }

    /// Reads one script within the size limit, or nil.
    nonisolated static func readScript(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url), data.count <= scriptSizeLimit else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Parses and validates the manifest and script file without evaluating the script.
    /// Evaluating `main.js` (and creating its engine) happens at startup, which
    /// only enabling the plugin reaches.
    static func load(folder: URL, host: PluginHost) throws -> JavaScriptPlugin {
        JavaScriptPlugin(scanned: try scan(folder: folder), host: host)
    }

    /// The file-system half of `load`, safe off the main actor.
    nonisolated static func scan(folder: URL) throws -> Scanned {
        if (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            throw JavaScriptPluginError.missingManifest
        }
        let manifestURL = folder.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifestURL) else { throw JavaScriptPluginError.missingManifest }
        guard data.count <= manifestSizeLimit else { throw JavaScriptPluginError.manifestTooLarge }
        let decoded: ScriptManifest
        do { decoded = try JSONDecoder().decode(ScriptManifest.self, from: data) }
        catch { throw JavaScriptPluginError.invalidManifest(String(describing: error)) }
        let manifest = try decoded.pluginManifest()
        if PluginHost.builtInPluginIDs.contains(manifest.id) {
            throw JavaScriptPluginError.reservedID(manifest.id)
        }
        let scriptURL = folder.appendingPathComponent("main.js")
        guard let scriptData = try? Data(contentsOf: scriptURL), String(data: scriptData, encoding: .utf8) != nil else {
            throw JavaScriptPluginError.missingScript
        }
        guard scriptData.count <= scriptSizeLimit else { throw JavaScriptPluginError.scriptTooLarge }
        var seen: Set<String> = []
        let commands = try (decoded.commands ?? []).prefix(20).map { command -> PluginCommand in
            guard PluginCommand.isValidName(command.name), seen.insert(command.name).inserted else {
                throw JavaScriptPluginError.invalidManifest("commands.\(command.name)")
            }
            return PluginCommand(name: command.name, summary: command.description ?? "")
        }
        return Scanned(manifest: manifest, commands: commands, folder: folder, scriptURL: scriptURL)
    }

    func start(runtime: PluginRuntime) {
        guard engine == nil, startup == nil, let starts = host?.starts(for: manifest.id) else { return }
        let instance = UUID()
        engineID = instance
        let id = manifest.id
        let url = sourceURL
        let schema = Dictionary(uniqueKeysWithValues: manifest.settings.map { ($0.key, $0) })
        startup = Task { [weak self] in
            guard !Task.isCancelled else { return }
            do {
                let built = try await starts.make(url: url, schema: schema, onSet: { [weak self] key, value in
                    Task { @MainActor [weak self] in
                        guard let self, await ready(instance) else { return }
                        host?.setSetting(pluginID: id, key: key, value: value)
                    }
                }, onLog: { [weak self] line in
                    Task { @MainActor [weak self] in
                        guard let self, await ready(instance) else { return }
                        host?.log(pluginID: id, line)
                    }
                })
                guard let self, engineID == instance else { return }
                engine = built
                startup = nil
                pushSettings()
                if built.hooks.contains("renderContent") { host?.invalidateDisplay() }
            } catch {
                guard let self, engineID == instance else { return }
                startup = nil
                host?.reportFailure(pluginID: id, message: error.localizedDescription, fatal: true)
            }
        }
    }

    private func ready(_ instance: UUID) async -> Bool {
        guard engineID == instance else { return false }
        await startup?.value
        return engineID == instance && engine != nil
    }

    func stop() {
        engineID = UUID()
        startup?.cancel()
        startup = nil
        engine = nil
        clearDisplayCache()
    }

    /// The memory watchdog: a hook that grew the process footprint past the budget
    /// while it ran disables the plugin with the reason shown, and its engine is
    /// abandoned and replaced on next enable.
    private func checkMemoryWatchdog(_ engine: JavaScriptEngine) {
        guard engine.consumeMemoryExceeded() else { return }
        host?.reportFailure(pluginID: manifest.id,
                            message: LocalizedString.string("plugins.error.memoryLimit"),
                            fatal: true)
    }

    func settingsDidChange() {
        clearDisplayCache()
        pushSettings()
    }

    private func pushSettings() {
        engine?.settings = host?.settingValues(pluginID: manifest.id) ?? [:]
    }

    /// The reply a send or edit hook may return instead of a plain string.
    private struct Reply: Decodable {
        struct Confirm: Decodable { var title: String; var message: String; var confirmLabel: String? }
        var content: String?
        var cancel: String?
        var confirm: Confirm?
    }

    private func contextJSON(_ channel: PluginChannelContext) -> [String: Any] {
        ["channelId": String(channel.channelID), "guildId": channel.guildID.map { String($0) } ?? NSNull(),
         "isDirectMessage": channel.isPrivate, "premiumType": channel.premiumType]
    }

    /// `onCommand(name, arguments, context)` returns the text to send, `{ cancel }` to show
    /// a notice, or nothing to just swallow the command.
    func runCommand(_ name: String, arguments: String, in channel: PluginChannelContext) async -> PluginCommandResult {
        guard await ready(engineID), let engine, engine.hooks.contains("onCommand"),
              let reply = await run("onCommand", [name, arguments, contextJSON(channel)]) else { return .handled(notice: nil) }
        if let reason = reply.cancel { return .handled(notice: String(reason.prefix(500))) }
        if let text = reply.content { return .send(String(text.prefix(4_000))) }
        return .handled(notice: nil)
    }

    func willSend(_ message: inout OutgoingMessage, in channel: PluginChannelContext) async -> PluginHookOutcome {
        guard await ready(engineID), let engine, engine.hooks.contains("onSend") else { return .proceed }
        let payload: [String: Any] = ["content": message.content, "stickerIds": message.stickerIDs.map { String($0) },
                                      "attachmentNames": message.attachments.map(\.filename)]
        guard let reply = await run("onSend", [payload, contextJSON(channel)]) else { return .proceed }
        return apply(reply, to: &message.content)
    }

    func willEdit(_ content: inout String, in channel: PluginChannelContext) async -> PluginHookOutcome {
        guard await ready(engineID), let engine, engine.hooks.contains("onEdit") else { return .proceed }
        guard let reply = await run("onEdit", [["content": content], contextJSON(channel)]) else { return .proceed }
        return apply(reply, to: &content)
    }

    /// What a `renderContent` result depends on: the message, its channel and its text.
    /// An edit changes the text, so it lands here as a new key.
    private struct DisplayTransformKey: Hashable {
        var id: Snowflake
        var channelID: Snowflake
        var content: String
    }

    /// Finished transforms by key; outer nil is not cached yet, inner nil is "unchanged".
    /// Cleared whenever the plugin (re)starts or a setting changes, as the host cache is.
    private var displayCache: [DisplayTransformKey: String?] = [:]
    static let displayLimit = 64
    private var waiting: [DisplayTransformKey] = []
    private var drawing: DisplayTransformKey?
    var displayInFlight: Int { waiting.count + (drawing == nil ? 0 : 1) }
    var queuedContentBytes: Int { waiting.reduce(drawing?.content.utf8.count ?? 0) { $0 + $1.content.utf8.count } }
    private(set) var displayPending = false
    private static let displayCacheLimit = 1_000

    private func clearDisplayCache() {
        displayGeneration = UUID()
        displayCache = [:]
        waiting = []
        drawing = nil
    }

    /// Runs off the main actor, never on it. This is called from row drawing (including
    /// the height sizer), so blocking here would stall scrolling on every uncached
    /// message. A cache miss draws the stored content now, computes the transform on the
    /// engine queue, and the host invalidates just that row when the result lands.
    func transformForDisplay(_ message: inout Message, known: PluginKnownMedia) -> Bool {
        displayPending = false
        guard let engine, engine.hooks.contains("renderContent"), !message.content.isEmpty else { return false }
        let key = DisplayTransformKey(id: message.id, channelID: message.channelID, content: message.content)
        if let cached = displayCache[key] {
            guard let text = cached, text != message.content else { return false }
            message.content = text
            message.hideContent = false
            return true
        }
        displayPending = true
        guard drawing != key else { return false }
        // The latest draw is our visibility signal. Replace stale edits and
        // discard the oldest waiting row before allocating any task or JSON.
        waiting.removeAll { $0.id == key.id && $0.channelID == key.channelID }
        if displayInFlight >= Self.displayLimit { waiting.removeFirst() }
        waiting.append(key)
        drawNext(engine)
        return false
    }

    private func drawNext(_ engine: JavaScriptEngine) {
        guard drawing == nil, let key = waiting.popLast() else { return }
        drawing = key
        let generation = displayGeneration
        Task { @MainActor [weak self] in
            guard self?.displayGeneration == generation else { return }
            let result = await Task.detached(priority: .userInitiated) { () -> Result<String?, JavaScriptPluginError> in
                guard let arguments = JavaScriptEngine.encode([key.content, ["channelId": String(key.channelID)]]) else {
                    return .success(nil)
                }
                return engine.invokeBlocking("renderContent", argumentsJSON: arguments, timeLimit: Self.displayTimeLimit)
            }.value
            guard let self, self.engine === engine else { return }
            checkMemoryWatchdog(engine)
            guard self.engine === engine, displayGeneration == generation else { return }
            drawing = nil
            landDisplayTransform(key: key, result: result)
            if self.engine === engine { drawNext(engine) }
        }
    }

    private func landDisplayTransform(key: DisplayTransformKey, result: Result<String?, JavaScriptPluginError>) {
        if displayCache.count >= Self.displayCacheLimit { displayCache.removeAll(keepingCapacity: true) }
        switch result {
        case .success(let json):
            report(success: true)
            let text = json.flatMap { try? JSONDecoder().decode(String.self, from: Data($0.utf8)) }
                .map { String($0.prefix(4_000)) }
            displayCache[key] = .some(text)
            if let text, text != key.content {
                host?.displayTransformLanded(messageID: key.id)
            }
        case .failure(let error):
            displayCache[key] = .some(nil)
            host?.reportFailure(pluginID: manifest.id, message: error.localizedDescription, fatal: error == .timedOut)
        }
    }

    private func run(_ hook: String, _ arguments: [Any]) async -> Reply? {
        guard let engine, let json = JavaScriptEngine.encode(arguments) else { return nil }
        let result = await Task.detached { engine.invokeBlocking(hook, argumentsJSON: json, timeLimit: Self.hookTimeLimit) }.value
        guard self.engine === engine else { return nil }
        checkMemoryWatchdog(engine)
        guard self.engine === engine else { return nil }
        switch result {
        case .success(let output):
            report(success: true)
            guard let output else { return nil }
            let data = Data(output.utf8)
            if let text = try? JSONDecoder().decode(String.self, from: data) { return Reply(content: text) }
            return try? JSONDecoder().decode(Reply.self, from: data)
        case .failure(let error):
            host?.reportFailure(pluginID: manifest.id, message: error.localizedDescription, fatal: error == .timedOut)
            return nil
        }
    }

    private func report(success: Bool) { host?.reportSuccess(pluginID: manifest.id) }

    private func apply(_ reply: Reply, to content: inout String) -> PluginHookOutcome {
        if let reason = reply.cancel { return .cancel(reason: String(reason.prefix(500))) }
        if let text = reply.content { content = String(text.prefix(4_000)) }
        if let confirm = reply.confirm {
            return .confirm(PluginConfirmation(title: String(confirm.title.prefix(200)), message: String(confirm.message.prefix(1_000)),
                                               confirmTitle: confirm.confirmLabel ?? LocalizedString.string("plugins.alert.continue")))
        }
        return .proceed
    }
}

/// Memory readings for the plugin watchdog. The primary signal is the heap of the
/// plugin's own virtual machine, read through JavaScriptCore's memory statistics
/// entry point (each plugin owns one VM, so other threads and plugins never count).
/// When that entry point is missing, process growth during the call is the fallback,
/// with a larger allowance because other threads also allocate in that window.
enum ProcessFootprint {
    private typealias MemoryStatistics = @convention(c) (JSContextRef) -> JSObjectRef?
    private static let memoryStatistics: MemoryStatistics? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "JSGetMemoryUsageStatistics") else { return nil }
        return unsafeBitCast(symbol, to: MemoryStatistics.self)
    }()

    /// Converts a raw JS `heapSize` reading to bytes, returning nil for non-finite or
    /// negative values and saturating at `UInt64.max` instead of trapping on `>= 2^64`.
    static func heapBytes(from size: Double) -> UInt64? {
        guard size.isFinite, size >= 0 else { return nil }
        return size >= 0x1p64 ? UInt64.max : UInt64(size)
    }

    /// The heap size of the context's virtual machine, or nil when it can't be read.
    static func scriptHeapBytes(_ context: JSContext) -> UInt64? {
        guard let memoryStatistics,
              let reference = context.jsGlobalContextRef,
              let object = memoryStatistics(reference),
              let property = JSValue(jsValueRef: object, in: context)?.forProperty("heapSize"),
              property.isNumber else { return nil }
        return heapBytes(from: property.toDouble())
    }

    /// Process growth allowed during one call when only the fallback is available.
    static let fallbackGrowthFactor: UInt64 = 4

    static func currentBytes() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutableBytes(of: &info) {
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO),
                      $0.baseAddress!.assumingMemoryBound(to: integer_t.self), &count)
        }
        return result == KERN_SUCCESS ? UInt64(info.resident_size) : 0
    }

    /// True when the footprint grew by more than the budget between two readings.
    static func exceedsBudget(before: UInt64, after: UInt64, budget: UInt64) -> Bool {
        after > before && after - before > budget
    }
}

/// A serial loader per plugin ID. A blocked JS queue retains its VM and slot
/// even after a timeout, stop or rescan. Only actual release returns capacity.
final class EngineStarts: Sendable {
    let queue = DispatchQueue(label: "app.panecord.plugin.start")
    private let slots = DispatchSemaphore(value: 2)

    final class Slot: Sendable {
        private let slots: DispatchSemaphore
        init?(_ slots: DispatchSemaphore) {
            guard slots.wait(timeout: .now()) == .success else { return nil }
            self.slots = slots
        }
        deinit { slots.signal() }
    }

    private final class Cancellation: Sendable {
        let stopped = Atomic(false)
    }

    func make(url: URL, schema: [String: PluginSetting] = [:],
              onSet: @escaping @Sendable (String, PluginValue) -> Void,
              onLog: @escaping @Sendable (String) -> Void) async throws -> JavaScriptEngine {
        let cancelled = Cancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    continuation.resume(with: Result {
                        guard !cancelled.stopped.load(ordering: .relaxed) else { throw CancellationError() }
                        guard let slot = Slot(self.slots) else { throw JavaScriptPluginError.timedOut }
                        guard let source = JavaScriptPlugin.readScript(url) else { throw JavaScriptPluginError.missingScript }
                        return try JavaScriptEngine(source: source, sourceURL: url, timeLimit: JavaScriptPlugin.hookTimeLimit,
                                                   memoryBudget: JavaScriptPlugin.memoryBudget, slot: slot, schema: schema, onSet: onSet, onLog: onLog)
                    })
                }
            }
        } onCancel: { cancelled.stopped.store(true, ordering: .relaxed) }
    }
}

/// One script's virtual machine. Everything that touches the context runs on `queue`.
final class JavaScriptEngine: @unchecked Sendable {
    private let queue: DispatchQueue
    private let slot: EngineStarts.Slot?
    private let virtualMachine: JSVirtualMachine
    private var context: JSContext!
    private var dispatcher: JSValue?
    private var pendingException: String?
    private let lock = NSLock()
    private var settingsStorage: [String: PluginValue] = [:]
    /// Set when a call overruns its limit; the queue may still be busy, so every later
    /// call fails at once. The plugin replaces a wedged engine with a fresh VM on its
    /// next enable and abandons this one (see docs/plugins.md for the residual risk).
    private var wedged = false
    /// Set inside the call when the VM's heap is past `memoryBudget` afterwards (or,
    /// without heap statistics, when the process grew past the fallback allowance).
    private var memoryExceeded = false
    private let memoryBudget: UInt64

    /// Reads and clears the watchdog flag. The plugin disables itself when set.
    func consumeMemoryExceeded() -> Bool {
        lock.withLock { let value = memoryExceeded; memoryExceeded = false; return value }
    }

    var isWedged: Bool { lock.withLock { wedged } }
    private let timeLimit: TimeInterval
    /// Functions the script exported, read once after loading.
    private(set) var hooks: Set<String> = []

    var settings: [String: PluginValue] {
        get { lock.withLock { settingsStorage } }
        set { lock.withLock { settingsStorage = newValue } }
    }

    init(source: String, sourceURL: URL, timeLimit: TimeInterval, memoryBudget: UInt64 = 128 * 1024 * 1024,
         slot: EngineStarts.Slot? = nil, schema: [String: PluginSetting] = [:],
         onSet: @escaping @Sendable (String, PluginValue) -> Void,
         onLog: @escaping @Sendable (String) -> Void) throws {
        self.slot = slot
        self.timeLimit = timeLimit
        self.memoryBudget = memoryBudget
        self.queue = DispatchQueue(label: "app.panecord.plugin.\(sourceURL.deletingLastPathComponent().lastPathComponent)")
        self.virtualMachine = JSVirtualMachine()
        // Wait with a deadline, so a top-level loop cannot hang the caller even when the
        // VM's own time limit is unavailable.
        let box = ResultBox()
        let done = DispatchSemaphore(value: 0)
        queue.async {
            let failure = self.setUp(source: source, sourceURL: sourceURL, schema: schema, onSet: onSet, onLog: onLog)
            box.set(failure.map { .failure($0) } ?? .success(nil))
            done.signal()
        }
        guard done.wait(timeout: .now() + timeLimit + 1) == .success else { throw JavaScriptPluginError.timedOut }
        if case .failure(let failure)? = box.value { throw failure }
    }

    private func setUp(source: String, sourceURL: URL,
                       schema: [String: PluginSetting],
                       onSet: @escaping @Sendable (String, PluginValue) -> Void,
                       onLog: @escaping @Sendable (String) -> Void) -> JavaScriptPluginError? {
        guard let context = JSContext(virtualMachine: virtualMachine) else { return .scriptFailed("context") }
        self.context = context
        context.name = sourceURL.deletingLastPathComponent().lastPathComponent
        context.exceptionHandler = { [weak self] _, exception in
            self?.pendingException = exception?.toString() ?? "exception"
        }
        Self.applyTimeLimit(context, seconds: timeLimit)

        let log: @convention(block) (JSValue) -> Void = { value in
            onLog(String((value.toString() ?? "").prefix(1_000)))
        }
        let get: @convention(block) (String) -> Any? = { [weak self] key in
            switch self?.settings[key] {
            case .bool(let value)?: value
            case .int(let value)?: value
            case .string(let value)?: value
            case nil: nil
            }
        }
        let set: @convention(block) (String, JSValue) -> Void = { [weak self] key, value in
            guard let setting = schema[key] else { return }
            let converted: PluginValue
            if value.isBoolean { converted = .bool(value.toBool()) }
            else if value.isNumber { converted = .int(Int(value.toInt32())) }
            else if value.isString, let text = value.toString() { converted = .string(text) }
            else { return }
            guard let valid = setting.validated(converted) else { return }
            self?.lock.withLock { self?.settingsStorage[key] = valid }
            onSet(key, valid)
        }
        let api = JSValue(newObjectIn: context)
        let settings = JSValue(newObjectIn: context)
        settings?.setObject(get, forKeyedSubscript: "get" as NSString)
        settings?.setObject(set, forKeyedSubscript: "set" as NSString)
        api?.setObject(settings, forKeyedSubscript: "settings" as NSString)
        api?.setObject(log, forKeyedSubscript: "log" as NSString)
        context.setObject(api, forKeyedSubscript: "PaneCord" as NSString)
        context.evaluateScript("var module = { exports: {} }; var exports = module.exports;")

        let started = Date()
        context.evaluateScript(source, withSourceURL: URL(fileURLWithPath: sourceURL.lastPathComponent))
        if let exception = pendingException {
            pendingException = nil
            return Date().timeIntervalSince(started) >= timeLimit ? .timedOut : .scriptFailed(exception)
        }
        dispatcher = context.evaluateScript("""
        (function (name, args) {
            var hook = module.exports[name];
            if (typeof hook !== "function") { return null; }
            var result = hook.apply(module.exports, JSON.parse(args));
            return result === undefined ? null : JSON.stringify(result);
        })
        """)
        let names = context.evaluateScript("""
        Object.keys(module.exports).filter(function (key) { return typeof module.exports[key] === "function"; })
        """)?.toArray() as? [String] ?? []
        hooks = Set(names)
        return nil
    }

    static func encode(_ arguments: [Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(arguments),
              let data = try? JSONSerialization.data(withJSONObject: arguments) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Calls one exported function and waits at most a little longer than its limit. The
    /// result is the function's return value as JSON, or nil for `undefined`/`null`.
    func invokeBlocking(_ name: String, argumentsJSON: String, timeLimit: TimeInterval) -> Result<String?, JavaScriptPluginError> {
        if lock.withLock({ wedged }) { return .failure(.timedOut) }
        let box = ResultBox()
        let done = DispatchSemaphore(value: 0)
        queue.async { [self] in
            Self.applyTimeLimit(context, seconds: timeLimit)
            let started = Date()
            let footprintBefore = ProcessFootprint.currentBytes()
            let value = dispatcher?.call(withArguments: [name, argumentsJSON])
            let exceeded: Bool
            if let heap = ProcessFootprint.scriptHeapBytes(context) {
                exceeded = heap > memoryBudget
            } else {
                exceeded = ProcessFootprint.exceedsBudget(before: footprintBefore, after: ProcessFootprint.currentBytes(),
                                                          budget: memoryBudget * ProcessFootprint.fallbackGrowthFactor)
            }
            if exceeded { lock.withLock { memoryExceeded = true } }
            if let exception = pendingException {
                pendingException = nil
                if Date().timeIntervalSince(started) >= timeLimit {
                    // The VM interrupted the call, but a plugin that hangs once is not
                    // trusted again: mark wedged so it is replaced on next enable.
                    lock.withLock { wedged = true }
                    box.set(.failure(.timedOut))
                } else {
                    box.set(.failure(.scriptFailed(exception)))
                }
            } else if let value, value.isString {
                box.set(.success(value.toString()))
            } else {
                box.set(.success(nil))
            }
            done.signal()
        }
        // The VM stops a runaway call itself; this only guards against it failing to.
        if done.wait(timeout: .now() + timeLimit + 1) == .timedOut {
            lock.withLock { wedged = true }
            return .failure(.timedOut)
        }
        return box.value ?? .success(nil)
    }

    // MARK: Execution time limit

    /// `JSContextGroupSetExecutionTimeLimit` is exported by JavaScriptCore but not in its
    /// public headers. Without it a runaway script cannot be interrupted, so the caller's
    /// own timeout marks the engine wedged instead.
    private typealias ShouldTerminate = @convention(c) (JSContextRef?, UnsafeMutableRawPointer?) -> Bool
    private typealias SetTimeLimit = @convention(c) (JSContextGroupRef?, Double, ShouldTerminate?, UnsafeMutableRawPointer?) -> Void
    private static let setTimeLimit: SetTimeLimit? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "JSContextGroupSetExecutionTimeLimit") else { return nil }
        return unsafeBitCast(symbol, to: SetTimeLimit.self)
    }()
    static var canInterrupt: Bool { setTimeLimit != nil }

    private static func applyTimeLimit(_ context: JSContext, seconds: TimeInterval) {
        guard let setTimeLimit, let reference = context.jsGlobalContextRef else { return }
        setTimeLimit(JSContextGetGroup(reference), seconds, { _, _ in true }, nil)
    }
}

private final class ResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Result<String?, JavaScriptPluginError>?
    var value: Result<String?, JavaScriptPluginError>? { lock.withLock { stored } }
    func set(_ value: Result<String?, JavaScriptPluginError>) { lock.withLock { stored = value } }
}
