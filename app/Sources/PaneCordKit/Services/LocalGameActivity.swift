import AppKit
import Observation

/// Watches regular application bundles, sharing only the matched game title.
@MainActor
final class RunningGames {
    private var observers: [NotificationCenter.ObservationToken] = []
    private var games: [pid_t: String] = [:]
    private var selected: pid_t?
    private let changed: (String?) -> Void
    private var catalog: MacGameCatalog?
    private var loading: Task<Void, Never>?
    private var lastName: String?
    private let registry: RegisteredGames
    private var registryObserver: (any NSObjectProtocol)?

    /// Bumped by every scan, workspace launch/terminate and `stop()`; a scan finishing
    /// under an older value is dropped so it cannot overwrite a newer event.
    private(set) var scanGeneration: UInt64 = 0
    private var scanInFlight = false

    init(defaults: UserDefaults = .standard, catalogFile: URL? = MacGameCatalog.defaultFile,
         loadCatalog: (() async throws -> [String: String])? = nil,
         registry: RegisteredGames = .shared, changed: @escaping (String?) -> Void) {
        self.registry = registry
        self.changed = changed
        let workspace = NSWorkspace.shared
        let center = workspace.notificationCenter
        observers = [
            center.addObserver(of: workspace, for: .didLaunchApplication) { [weak self] event in
                self?.workspaceChanged()
                self?.record(event.application)
                self?.selectGame()
            },
            center.addObserver(of: workspace, for: .didTerminateApplication) { [weak self] event in
                guard let self else { return }
                workspaceChanged()
                guard games.removeValue(forKey: event.application.processIdentifier) != nil else { return }
                selectGame()
            }
        ]
        registryObserver = NotificationCenter.default.addObserver(
            forName: RegisteredGames.didChange, object: registry, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rescan() }
        }
        guard let loadCatalog else { rescan(); return }
        // Reading and decoding the catalog file happens off the main actor.
        nonisolated(unsafe) let legacyDefaults = defaults
        loading = Task { [weak self] in
            let cached: MacGameCatalog? = await Task.detached(priority: .utility) {
                guard let catalogFile else { return nil }
                MacGameCatalog.migrateLegacy(from: legacyDefaults, to: catalogFile)
                return MacGameCatalog.cached(at: catalogFile)
            }.value
            guard !Task.isCancelled, let self else { return }
            catalog = cached
            rescan()
            guard cached?.fresh(at: Date()) != true else { return }
            guard let rules = try? await loadCatalog(), !Task.isCancelled else { return }
            let fresh = MacGameCatalog(rules: rules, fetched: Date())
            if let catalogFile { Task.detached(priority: .utility) { fresh.save(to: catalogFile) } }
            catalog = fresh
            rescan()
        }
    }

    /// Lists running apps on the main actor (cheap) and inspects their bundles and the
    /// catalog off it; the newest scan wins.
    private func rescan() {
        scanGeneration &+= 1
        scanInFlight = true
        let generation = scanGeneration
        var registered: [pid_t: String] = [:]
        var pending: [(pid: pid_t, url: URL, executable: URL?)] = []
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular, !app.isTerminated, let url = app.bundleURL else { continue }
            if let entry = registry.entry(path: url.standardizedFileURL.path) { registered[app.processIdentifier] = entry.name }
            else { pending.append((app.processIdentifier, url, app.executableURL)) }
        }
        let catalog = self.catalog
        let apps = pending
        Task { [weak self] in
            let found = await Task.detached(priority: .utility) {
                var result: [pid_t: String] = [:]
                for item in apps { result[item.pid] = Self.inspect(item.url, executable: item.executable, catalog: catalog) }
                return result
            }.value
            guard let self, generation == scanGeneration else { return }
            scanInFlight = false
            games = registered.merging(found) { registered, _ in registered }
            selectGame()
        }
    }

    /// Catalog match, then the bundle's own game category. Safe off the main actor.
    nonisolated static func inspect(_ url: URL, executable: URL?, catalog: MacGameCatalog?) -> String? {
        if let name = catalog?.name(for: url, executable: executable) { return name }
        guard let bundle = Bundle(url: url) else { return nil }
        let category = bundle.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String
        return gameName(category: category, displayName:
            bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
    }

    // Launch Services' game categories, including subgenres used as the primary category.
    nonisolated private static let categories = Set([
        "games", "action-games", "adventure-games", "arcade-games", "board-games", "card-games",
        "casino-games", "dice-games", "educational-games", "family-games", "kids-games", "music-games",
        "puzzle-games", "racing-games", "role-playing-games", "simulation-games", "sports-games",
        "strategy-games", "trivia-games", "word-games"
    ].map { "public.app-category." + $0 })

    nonisolated static func gameName(category: String?, displayName: @autoclosure () -> String?) -> String? {
        guard let category, categories.contains(category),
              let name = displayName()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty, name.unicodeScalars.count <= 128,
              !name.contains("/"), !name.contains("\\"),
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return nil }
        return name
    }

    private func record(_ app: NSRunningApplication) {
        guard app.activationPolicy == .regular, !app.isTerminated,
              let url = app.bundleURL else { return }
        games[app.processIdentifier] = Self.name(of: url, executable: app.executableURL,
                                                 catalog: catalog, registry: registry)
    }

    /// The name shared for one application: a registered name wins, then the catalog, then the
    /// system's game categories.
    static func name(of url: URL, executable: URL?, catalog: MacGameCatalog?, registry: RegisteredGames) -> String? {
        if let entry = registry.entry(path: url.standardizedFileURL.path) { return entry.name }
        return inspect(url, executable: executable, catalog: catalog)
    }

    private func selectGame() {
        if selected.flatMap({ games[$0] }) == nil { selected = games.keys.min() }
        let name = selected.flatMap { games[$0] }
        guard name != lastName else { return }
        lastName = name
        changed(name)
    }

    /// A launch or terminate supersedes a scan still running; that scan's snapshot predates
    /// the event, so a fresh one replaces it.
    func workspaceChanged() {
        scanGeneration &+= 1
        if scanInFlight { rescan() }
    }

    func stop() {
        scanGeneration &+= 1
        scanInFlight = false
        loading?.cancel()
        loading = nil
        if let registryObserver { NotificationCenter.default.removeObserver(registryObserver) }
        registryObserver = nil
        for token in observers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        observers.removeAll()
    }
}

@MainActor @Observable
final class LocalGameActivity {
    typealias Observe = (@escaping (String?) -> Void) -> () -> Void
    private let defaults: UserDefaults
    private let observe: Observe
    private let publish: (Snowflake, String?) throws -> Void
    private var account: Snowflake?
    private var allowed = false
    private(set) var enabled = false
    private(set) var error: String?
    @ObservationIgnored private var stopObserving: (() -> Void)?
    @ObservationIgnored private var lastName: String?
    @ObservationIgnored private var latestName: String?
    @ObservationIgnored private var nextUpdate: ContinuousClock.Instant = .now
    @ObservationIgnored private var pending: Task<Void, Never>?
    /// Bumped by `stop()` so a coalesced update that already finished sleeping cannot
    /// publish the departed account or clear a newer account's pending task.
    @ObservationIgnored private var generation: UInt64 = 0

    init(defaults: UserDefaults = .standard, observe: @escaping Observe = { changed in
        let games = RunningGames(changed: changed)
        return { games.stop() }
    }, publish: @escaping (Snowflake, String?) throws -> Void) {
        self.defaults = defaults
        self.observe = observe
        self.publish = publish
    }

    func configure(account: Snowflake?, allowed: Bool) {
        if self.account != account {
            stop()
            self.account = account
            enabled = account.map { defaults.bool(forKey: Self.key($0)) } ?? false
        }
        self.allowed = allowed
        reconcile()
    }

    func setEnabled(_ value: Bool) {
        guard let account else { return }
        defaults.set(value, forKey: Self.key(account))
        enabled = value
        reconcile()
    }

    private static func key(_ account: Snowflake) -> String { "localGameDetection.\(account)" }

    private func reconcile() {
        guard enabled, allowed, let account else { stop(); return }
        guard stopObserving == nil else { return }
        stopObserving = observe { [weak self] name in
            self?.update(name, account: account)
        }
    }

    private func update(_ name: String?, account: Snowflake) {
        guard self.account == account, enabled, allowed else { return }
        latestName = name
        guard name != lastName, pending == nil else { return }
        if nextUpdate <= .now {
            send(account)
        } else {
            // Coalesce rapid application restarts without polling when nothing changes.
            let deadline = nextUpdate
            let token = generation
            pending = Task { [weak self] in
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                guard let self, !Task.isCancelled, self.generation == token,
                      self.account == account, self.enabled, self.allowed else { return }
                self.pending = nil
                self.send(account)
            }
        }
    }

    private func send(_ account: Snowflake) {
        guard lastName != latestName else { return }
        do {
            try publish(account, latestName)
            lastName = latestName
            error = nil
            nextUpdate = .now.advanced(by: .seconds(5))
        } catch {
            self.error = ServiceErrorMessage.text(error)
        }
    }

    private func stop() {
        generation &+= 1
        stopObserving?()
        stopObserving = nil
        pending?.cancel()
        pending = nil
        if let account, lastName != nil {
            do { try publish(account, nil); error = nil }
            catch { self.error = ServiceErrorMessage.text(error) }
        }
        lastName = nil
        latestName = nil
        nextUpdate = .now
    }
}
