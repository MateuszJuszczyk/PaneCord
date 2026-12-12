import AppKit
import SwiftUI
import Foundation
import ObjectiveC
import PaneCordCore
import Testing
@testable import PaneCordKit

struct OfflineAccountLifecycleTests {
    @Test func switching() async {
        await #expect(processExitsWith: .success) {
            try await exercise(.success)
        }
    }

    @Test func rejectedSwitchRestoresA() async {
        await #expect(processExitsWith: .success) {
            try await exercise(.rejected)
        }
    }

    @Test func changingRoutesRetiresTheOldAccountAndLoginSheet() async {
        await #expect(processExitsWith: .success) {
            try await exercise(.proxy)
        }
    }

    @Test func languageChangeRebuildsTheEditorWithoutLosingEitherWindow() async {
        await #expect(processExitsWith: .success) {
            try await exercise(.language)
        }
    }

    @Test func thirtyRetirements() async {
        await #expect(processExitsWith: .success) {
            try await exercise(.cycles)
        }
    }
}

private enum Scenario { case success, rejected, cycles, proxy, language }

// AppSession creates models and activates shared services with .standard.
// Only replace the getter in a fresh exit-test process, before any service exists.
@MainActor private func exercise(_ scenario: Scenario) async throws {
    let name = "PaneCord.Tests.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let getter = try #require(class_getClassMethod(UserDefaults.self, #selector(getter: UserDefaults.standard)))
    let isolated: @convention(block) (AnyObject) -> UserDefaults = { _ in defaults }
    // Keep isolation through process exit, including any asynchronous shutdown.
    method_setImplementation(getter, imp_implementationWithBlock(isolated))
    try #require(UserDefaults.standard === defaults)
    for id in 1...2 { defaults.set(false, forKey: "richPresenceIPC.\(id)") }
    let folder = FileManager.default.temporaryDirectory.appending(path: name)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }

    let accounts = AccountRoster(defaults: defaults, tokens: MemoryAccountTokenStore())
    _ = accounts.upsert(SavedAccount(id: 2, username: "two", displayName: "Two"))
    try accounts.rememberToken("token-two", for: 2)
    let slot = TokenSlot("token-one")
    let plan = scenario == .cycles ? (0...30).map { (String(1 + $0 % 2), false) }
        : [("1", false), ("2", scenario == .rejected), ("1", false)]
    let clients = ClientSequence(scenario == .proxy ? [("1", false), ("1", false), ("1", false)] : plan)
    let session = AppSession(credentials: slot, clientFactory: { clients.next() },
                             accounts: accounts, toasts: ToastCenter(), identityDefaults: defaults)
    session.mediaPipeline = MediaPipeline(diskCache: false)
    let windows = WindowModelRegistry()
    session.windowRegistry = windows
    let calls = CallFactory(defaults: defaults)
    session.makeModel = { service in
        AppModel(service: service, sharedVoice: calls.makeController())
    }
    let plugins = try isolatedPlugins(in: folder, defaults: defaults)
    session.accountPlugins = plugins
    defer { windows.releaseAll(); session.stop() }
    session.restore()
    try await connected(session, 1)
    if scenario == .proxy {
        let http = ProxySettings(mode: .http, host: "127.0.0.1", port: "3128")
        let socks = ProxySettings(mode: .socks5, host: "::1", port: "1080")
        let retired = try #require(session.model)
        let before = try #require(calls.latest)
        try await before.begin(on: retired.voice)
        retired.voice.setControls(muted: true, deafened: true)
        session.applyProxyChange(http)
        try #require(retired.isRetired && session.model == nil)
        // The intermediate attempt is cancelled before it can create a core.
        session.applyProxyChange(socks)
        try await connected(session, 1)
        try #require(clients.snapshots == [nil, socks.proxy])
        let restored = try #require(session.model?.voice)
        try #require(!restored.isActive && restored.muted && restored.deafened)
        let after = try #require(calls.latest)
        restored.join(guild: 2, channel: 10, name: "test")
        let deadline = ContinuousClock.now + .seconds(5)
        while after.audio.capture == nil && .now < deadline { await Task.yield() }
        try #require(after.audio.capture != nil)
        after.monitor.noteInput(.modifiersChanged(NSEvent.ModifierFlags.control.rawValue))
        try #require(!after.audio.open && restored.muted && restored.deafened)
        let flags = await after.endpoint.voiceState()
        try #require(flags.muted && flags.deafened)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        session.applyProxyChange(ProxySettings())
        try await connected(session, 1)
        try #require(clients.snapshots == [nil, socks.proxy, nil])
        session.beginAddingAccount()
        session.usePasswordSignIn()
        session.presentWebLogin()
        try #require(session.webLoginPresented)
        let oldTicket = session.navigationAttempt
        session.applyProxyChange(http)
        try #require(session.navigationAttempt != oldTicket)
        try #require(!session.webLoginPresented && NetworkProxy.current == http.proxy)
        try #require(clients.made == 3)
        return
    }
    if scenario == .cycles {
        try await cycles(session, windows, calls: calls)
        return
    }

    let primary = try #require(session.model)
    let first = UUID(), second = UUID()
    _ = windows.model(for: first, primary: primary)
    let secondary = windows.model(for: second, primary: primary)
    try #require(secondary !== primary && secondary.voice === primary.voice)
    try await project(secondary, account: 1)
    if scenario == .language {
        let call = try #require(calls.latest)
        try await call.begin(on: primary.voice)
        await primary.select(channel: 10, loadHistory: false)
        await secondary.select(channel: 11, loadHistory: false)
        primary.setDraft("first window", for: 10)
        secondary.setDraft("second window", for: 11)
        let language = LocalizationStore(defaults: defaults)
        let editors = try [primary, secondary].map { _ in try HiddenPasteEditor(language: language.language) }
        defer { editors.forEach { $0.detach() } }
        let previous = try editors.map { try $0.monitor() }
        language.setLanguage("pl", defaults: defaults)
        for (index, editor) in editors.enumerated() {
            editor.setLanguage(language.language)
            let current = try editor.monitor()
            try #require(current !== previous[index])
            try #require(previous[index].window == nil)
            try #require(current.window === editor.window)
            try #require(current.acceptsPaste(in: editor.window))
            try #require(!current.acceptsPaste(in: editors[1 - index].window))
            try #require(!previous[index].acceptsPaste(in: editor.window))
            try #require(!previous[index].acceptsPaste(in: nil))
        }
        try #require(windows.model(for: first, primary: primary) === primary)
        try #require(windows.model(for: second, primary: primary) === secondary)
        try #require(primary.selectedChannelID == 10 && secondary.selectedChannelID == 11)
        try #require(primary.draft(for: 10) == "first window")
        try #require(secondary.draft(for: 11) == "second window")
        try #require(primary.voice === secondary.voice && primary.voice.isActive)
        try #require(call.audio.open && !call.audio.stopped)
        return
    }
    secondary.setDraft("private A", for: 10)
    try #require(primary.draft(for: 10) == "private A")
    primary.inbox.record(IncomingNotification(channel: 10, message: 20, guild: 2, authorID: 3,
        authorName: "sender", content: "mention A", mentionsMe: true, isDM: false))
    primary.channelList.setFavourite(10, true)
    MediaPipeline.mockSchemeEnabled = true
    defer { MediaPipeline.mockSchemeEnabled = false }
    let center = DownloadCenter.shared
    let source = try #require(URL(string: "panecord-mock://image/test?w=64&h=64"))
    let file = folder.appending(path: "existing.png")
    let saved = center.save(source, to: file)
    await center.wait(saved)
    try #require(center.downloads.first?.state == .finished)
    let bytes = try Data(contentsOf: file)
    let history = DownloadCenter.historyKey + ".1"
    try #require(defaults.array(forKey: history)?.count == 1)

    let call = try #require(calls.latest)
    try await call.begin(on: primary.voice)
    let context = PluginChannelContext(channelID: 10, guildID: 2, premiumType: 0, permissions: .all)
    _ = await plugins.prepareEdit("ready", context: context)
    let script = try #require(plugins.script("render"))
    let row = Message(id: 99, channelID: 10, author: User(id: 3, username: "u", displayName: "u", avatarHue: 0),
                      content: "private A", timestamp: Date())
    let revision = plugins.displayLandingRevision

    // No actor hop before switchAccount. The transfer can only return after reset.
    let replacement = try #require(URL(string: "panecord-mock://image/late?w=96&h=96"))
    let pending = center.save(replacement, to: file)
    let tasks = try #require(Mirror(reflecting: center).descendant("tasks") as? [UUID: Task<Void, Never>])
    let late = try #require(tasks[pending])
    _ = plugins.displayMessage(row)
    try #require(script.displayInFlight == 1)
    plugins.media.record(guild: 2, emojis: [CustomEmoji(id: 42, name: "A", animated: false, url: nil)])
    primary.voice.setControls(muted: true, deafened: false)
    session.switchAccount(to: 2)
    try #require(session.model == nil && center.downloads.isEmpty)
    try #require(late.isCancelled)
    try #require(plugins.media.emoji[42] == nil)
    try #require(script.displayInFlight == 0)
    try #require(primary.isRetired && secondary.isRetired)
    try #require(windows.projections(for: primary).count == 1)
    try #require(!primary.voice.isActive && !call.audio.open && call.audio.stopped)
    // The old hardware callback can still be retained by the OS.
    call.audio.deliver()
    secondary.setDraft("retired editor", for: 10)
    primary.setDraft("late primary", for: 10)
    secondary.flushDrafts()
    let next: Snowflake = scenario == .rejected ? 1 : 2
    try await connected(session, next)
    await late.value
    try #require(await call.endpoint.frames == 1)
    try #require(plugins.displayLandingRevision == revision)
    try #require(!plugins.landedDisplayMessageIDs.contains(99))
    try #require(try Data(contentsOf: file) == bytes)
    try #require(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)) == ["existing.png", "plugins"])
    let current = try #require(session.model)
    try #require(current.voice.muted == (next == 1) && !current.voice.isActive)
    let other = windows.model(for: second, primary: current)
    try #require(current !== primary && other !== secondary)
    try await project(other, account: next)
    for model in [current, other] {
        try #require(model.draft(for: 10) == (next == 1 ? "private A" : ""))
        try #require(model.inbox.entries.map(\.preview) == (next == 1 ? ["mention A"] : []))
        try #require(model.channelList.isFavourite(10) == (next == 1))
    }
    try #require(center.downloads.map(\.destination) == (next == 1 ? [file] : []))
    if scenario == .rejected {
        try #require(try slot.load() == "token-one")
        try #require(try accounts.tokens.token(for: 2) == nil)
        return
    }

    // Characterize Forget independently of sign-out. Read persisted values back
    // through fresh stores so a live A model cannot mask a deletion.
    current.setDraft("private B", for: 10)
    current.flushDrafts()
    current.channelList.setFavourite(11, true)
    current.inbox.record(IncomingNotification(channel: 11, message: 21, guild: 2, authorID: 3,
        authorName: "sender", content: "mention B", mentionsMe: true, isDM: false))
    let selection = ChannelSelection(guild: 2, channel: 10)
    for id: Snowflake in [1, 2] { AppSession.storeSelection(selection, for: id) }
    let savedB = center.save(source, to: folder.appending(path: "B.png"))
    await center.wait(savedB)
    try #require(center.downloads.first?.state == .finished)
    session.removeAccount(1)
    try #require(session.savedAccounts.map(\.id) == [2])
    try #require(try accounts.tokens.token(for: 1) == nil)
    try #require(try accounts.tokens.token(for: 2) == "token-two")
    try #require(try slot.load() == "token-two")
    try #require(session.model === current && session.activeAccountID == 2)
    try #require(AppSession.loadSelection(for: 1) == nil)
    try #require(AppSession.loadSelection(for: 2) == selection)
    try #require(defaults.object(forKey: history) == nil)
    try #require(defaults.array(forKey: DownloadCenter.historyKey + ".2")?.count == 1)
    try #require(try Data(contentsOf: file) == bytes)
    for id: Snowflake in [1, 2] {
        let data = try #require(defaults.data(forKey: AppModel.draftsStorageKey(id)))
        let drafts = try JSONDecoder().decode([String: String].self, from: data)
        try #require(drafts["10"] == (id == 1 ? "private A" : "private B"))
        let preferences = ChannelListPreferences(defaults: defaults)
        preferences.activate(account: id)
        try #require(preferences.favourites == [id == 1 ? 10 : 11])
    }
    let inbox = MentionInboxStore(defaults: defaults)
    inbox.activate(account: 1)
    try #require(inbox.entries.map(\.preview) == ["mention A"])
    inbox.activate(account: 2)
    try #require(inbox.entries.map(\.preview) == ["mention B"])
}

@MainActor private func connected(_ session: AppSession, _ id: Snowflake) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while session.model == nil && ContinuousClock.now < deadline { await Task.yield() }
    let model = try #require(session.model)
    try #require(session.activeAccountID == id)
    try await project(model, account: id)
}

@MainActor private func project(_ model: AppModel, account id: Snowflake) async throws {
    // The initial gateway batch can supersede our refresh while it awaits the core.
    await model.refreshAccount()
    let deadline = ContinuousClock.now + .seconds(5)
    while model.currentUser == nil && ContinuousClock.now < deadline { await Task.yield() }
    try #require(model.currentUser?.id == id)
}

@MainActor private func cycles(_ session: AppSession, _ windows: WindowModelRegistry, calls: CallFactory) async throws {
    let first = UUID()
    let retired = NSHashTable<AnyObject>.weakObjects()
    var descriptors: [Int] = []
    for cycle in 1...30 {
        do {
            let primary = try #require(session.model)
            _ = windows.model(for: first, primary: primary)
            let second = UUID()
            let secondary = windows.model(for: second, primary: primary)
            try #require(windows.projections(for: primary).count == 2)
            for model in [primary, secondary] {
                retired.add(model)
                let observers = try #require(Mirror(reflecting: model).descendant("observers") as? [any NSObjectProtocol])
                try #require(!observers.isEmpty)
                for observer in observers { retired.add(observer) }
            }
            let call = try #require(calls.latest)
            try await call.begin(on: primary.voice)
            retired.add(primary.voice)
            retired.add(call.audio)
            retired.add(call.endpoint)
            retired.add(call.monitor)
            retired.add(call.observer)
            let client = try #require(Mirror(reflecting: session).descendant("client") as? PaneClient)
            retired.add(client)
            windows.release(second)
            try #require(windows.projections(for: primary).count == 1)
        }
        let next = Snowflake(1 + cycle % 2)
        let changes = try #require(Mirror(reflecting: session).descendant("changesTask") as? Task<Void, Never>)
        session.switchAccount(to: next)
        try #require(changes.isCancelled)
        try await connected(session, next)
        await changes.value
        let deadline = ContinuousClock.now + .seconds(2)
        while !retired.allObjects.isEmpty && ContinuousClock.now < deadline { await Task.yield() }
        let survivors = retired.allObjects.map { String(describing: type(of: $0)) }
        try #require(survivors.isEmpty, "cycle \(cycle), retained \(survivors)")
        descriptors.append(try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count)
    }
    // Allow lazy framework setup and transient dispatch descriptors. A leak
    // of even one descriptor per cycle would grow by 20 across these samples.
    let warm = descriptors[5..<10].sorted()[2]
    let end = descriptors.suffix(5).sorted()[2]
    FileHandle.standardError.write(Data("ACCOUNT_CYCLES warmFD=\(warm) finalFD=\(end) retained=0\n".utf8))
    try #require(end <= warm + 6, "descriptors by cycle: \(descriptors)")
}

@MainActor private func isolatedPlugins(in folder: URL, defaults: UserDefaults) throws -> PluginHost {
    let directory = folder.appending(path: "plugins")
    let plugin = directory.appending(path: "render")
    try FileManager.default.createDirectory(at: plugin, withIntermediateDirectories: true)
    let manifest = #"{"id":"render","name":"Render","description":"test","author":"test","version":"1","settings":[]}"#
    try manifest.write(to: plugin.appending(path: "manifest.json"), atomically: true, encoding: .utf8)
    try "module.exports.renderContent = text => text + '!';"
        .write(to: plugin.appending(path: "main.js"), atomically: true, encoding: .utf8)
    let host = PluginHost(defaults: defaults, directory: directory, builtIns: { [] })
    host.setEnabled("render", true)
    return host
}

// The real controller runs its capture and submission tasks. Replace only the
// microphone, device observer and remote voice endpoint at the process boundary.
@MainActor private final class CallFactory {
    private let defaults: UserDefaults
    private(set) var latest: ActiveCall?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        var settings = VoiceDeviceSettings()
        settings.inputMode = .pushToTalk
        settings.pushToTalkShortcut = .control
        settings.save(to: defaults)
    }

    func makeController() -> VoiceController {
        let call = ActiveCall()
        latest = call
        return VoiceController(service: call.endpoint, permission: { true },
            makeAudio: { capture in
                call.audio.capture = capture
                return call.audio
            }, makeDeviceObserver: { _ in call.observer }, keyMonitor: call.monitor, defaults: defaults)
    }
}

@MainActor private final class ActiveCall {
    let endpoint = AudioEndpoint()
    let audio = CaptureSource()
    let observer = DeviceObserver()
    let monitor = PushToTalkKeyMonitor(isTrusted: { false })

    func begin(on voice: VoiceController) async throws {
        voice.join(guild: 2, channel: 10, name: "test")
        let deadline = ContinuousClock.now + .seconds(3)
        while audio.capture == nil && .now < deadline { await Task.yield() }
        try #require(audio.capture != nil && !audio.open)
        monitor.noteInput(.modifiersChanged(NSEvent.ModifierFlags.control.rawValue))
        try #require(audio.open && voice.isActive)
        audio.deliver()
        while await endpoint.frames == 0 && .now < deadline { await Task.yield() }
        try #require(await endpoint.frames == 1)
    }
}

private actor AudioEndpoint: VoiceClientService {
    private var state = VoiceSessionState(generation: 1, guild: nil, channel: nil, phase: "idle", muted: false, deafened: false)
    private(set) var frames = 0

    func joinVoice(guild: UInt64, channel: UInt64) async throws {
        state.guild = guild
        state.channel = channel
        state.phase = "connected"
    }
    func leaveVoice() async { state.channel = nil; state.phase = "idle" }
    func setVoiceControls(muted: Bool, deafened: Bool) async throws { state.muted = muted; state.deafened = deafened }
    func voiceState() async -> VoiceSessionState { state }
    func submitVoicePCM(generation: UInt64, samples: [Int16]) async throws { frames += 1 }
    func receiveVoicePCM(generation: UInt64) async -> [VoiceUserAudioFrame] { [] }
}

@MainActor private final class CaptureSource: VoiceAudioDevice {
    var capture: (@Sendable ([Int16]) -> Void)?
    var deviceError: String? { nil }
    private(set) var open = false
    private(set) var stopped = false

    func start() throws {}
    func stop() { stopped = true }
    func clearPlayback() {}
    func enqueuePlayback(_ samples: [Int16]) {}
    func apply(_ settings: VoiceDeviceSettings) -> String? { nil }
    func setCaptureGate(_ gate: PushToTalkGate) { open = gate.forwards }
    func deliver() { capture?(Array(repeating: 1, count: 1920)) }
}

@MainActor private final class DeviceObserver: VoiceDeviceObserving {
    func start() {}
    func stop() {}
}

/// Exercise the same .id(language) replacement as MainWindowRoot. These
/// windows are never ordered on screen or made key, and receive no input.
@MainActor private final class HiddenPasteEditor {
    let window: NSWindow
    let host: NSHostingView<AnyView>
    static func content(_ language: String?) -> AnyView {
        AnyView(ComposerPasteMonitor(isActive: true, paste: { _ in }).id(language))
    }
    init(language: String?) throws {
        _ = NSApplication.shared
        window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 400, height: 100),
                          styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        host = NSHostingView(rootView: Self.content(language))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
    }
    func setLanguage(_ language: String?) {
        host.rootView = Self.content(language)
        host.layoutSubtreeIfNeeded()
    }
    func monitor() throws -> ComposerPasteMonitor.MonitorView {
        func monitors(_ view: NSView) -> [ComposerPasteMonitor.MonitorView] {
            if let monitor = view as? ComposerPasteMonitor.MonitorView { return [monitor] }
            return view.subviews.flatMap { monitors($0) }
        }
        let attached = monitors(host)
        try #require(attached.count == 1)
        return try #require(attached.first)
    }
    func detach() { window.contentView = nil; window.close() }
}
