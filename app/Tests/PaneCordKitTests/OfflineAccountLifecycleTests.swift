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

    @Test func thirtyRetirements() async {
        await #expect(processExitsWith: .success) {
            try await exercise(.cycles)
        }
    }
}

private enum Scenario { case success, rejected, cycles }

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
    let clients = ClientSequence(plan)
    let session = AppSession(credentials: slot, clientFactory: { clients.next() },
                             accounts: accounts, toasts: ToastCenter(), identityDefaults: defaults)
    session.mediaPipeline = MediaPipeline(diskCache: false)
    let windows = WindowModelRegistry()
    session.windowRegistry = windows
    defer { windows.releaseAll(); session.stop() }
    session.restore()
    try await connected(session, 1)
    if scenario == .cycles {
        try await cycles(session, windows)
        return
    }

    let primary = try #require(session.model)
    let first = UUID(), second = UUID()
    _ = windows.model(for: first, primary: primary)
    let secondary = windows.model(for: second, primary: primary)
    try #require(secondary !== primary && secondary.voice === primary.voice)
    try await project(secondary, account: 1)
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

    // No actor hop before switchAccount. The transfer can only return after reset.
    let replacement = try #require(URL(string: "panecord-mock://image/late?w=96&h=96"))
    let pending = center.save(replacement, to: file)
    let tasks = try #require(Mirror(reflecting: center).descendant("tasks") as? [UUID: Task<Void, Never>])
    let late = try #require(tasks[pending])
    PluginHost.shared.media.record(guild: 2, emojis: [CustomEmoji(id: 42, name: "A", animated: false, url: nil)])
    session.switchAccount(to: 2)
    try #require(session.model == nil && center.downloads.isEmpty)
    try #require(late.isCancelled)
    try #require(PluginHost.shared.media.emoji[42] == nil)
    let next: Snowflake = scenario == .rejected ? 1 : 2
    try await connected(session, next)
    await late.value
    try #require(try Data(contentsOf: file) == bytes)
    try #require(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["existing.png"])
    let current = try #require(session.model)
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

@MainActor private func cycles(_ session: AppSession, _ windows: WindowModelRegistry) async throws {
    let first = UUID()
    let retired = NSHashTable<AnyObject>.weakObjects()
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
            retired.add(primary.voice)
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
    }
}
