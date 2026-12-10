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

    init(defaults: UserDefaults = .standard, loadCatalog: (() async throws -> [String: String])? = nil,
         registry: RegisteredGames = .shared, changed: @escaping (String?) -> Void) {
        self.registry = registry
        self.changed = changed
        let workspace = NSWorkspace.shared
        let center = workspace.notificationCenter
        observers = [
            center.addObserver(of: workspace, for: .didLaunchApplication) { [weak self] event in
                self?.record(event.application)
                self?.selectGame()
            },
            center.addObserver(of: workspace, for: .didTerminateApplication) { [weak self] event in
                guard let self, games.removeValue(forKey: event.application.processIdentifier) != nil else { return }
                selectGame()
            }
        ]
        registryObserver = NotificationCenter.default.addObserver(
            forName: RegisteredGames.didChange, object: registry, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rescan() }
        }
        if loadCatalog != nil { catalog = MacGameCatalog.cached(in: defaults) }
        rescan()
        if let loadCatalog, catalog?.fresh(at: Date()) != true {
            loading = Task { [weak self] in
                guard let rules = try? await loadCatalog(), !Task.isCancelled, let self else { return }
                let fresh = MacGameCatalog(rules: rules, fetched: Date())
                fresh.save(in: defaults)
                catalog = fresh
                rescan()
            }
        }
    }

    private func rescan() {
        games.removeAll()
        for app in NSWorkspace.shared.runningApplications { record(app) }
        selectGame()
    }

    // Launch Services' game categories, including subgenres used as the primary category.
    private static let categories = Set([
        "games", "action-games", "adventure-games", "arcade-games", "board-games", "card-games",
        "casino-games", "dice-games", "educational-games", "family-games", "kids-games", "music-games",
        "puzzle-games", "racing-games", "role-playing-games", "simulation-games", "sports-games",
        "strategy-games", "trivia-games", "word-games"
    ].map { "public.app-category." + $0 })

    static func gameName(category: String?, displayName: @autoclosure () -> String?) -> String? {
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
        if let name = catalog?.name(for: url, executable: executable) { return name }
        guard let bundle = Bundle(url: url) else { return nil }
        let category = bundle.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String
        return gameName(category: category, displayName:
            bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
    }

    private func selectGame() {
        if selected.flatMap({ games[$0] }) == nil { selected = games.keys.min() }
        let name = selected.flatMap { games[$0] }
        guard name != lastName else { return }
        lastName = name
        changed(name)
    }

    func stop() {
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
            pending = Task { [weak self] in
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                self?.pending = nil
                self?.send(account)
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
