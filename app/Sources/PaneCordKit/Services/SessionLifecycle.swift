import AppKit
import Network
import PaneCordCore

/// Owned only by a real session. Injected sources let tests avoid system observers.
@MainActor
protocol LifecycleSource: AnyObject {
    func start(_ receive: @escaping @MainActor (SystemEvent) -> Void)
    func stop()
}

@MainActor
final class MacLifecycleSource: LifecycleSource {
    private var observer: NSObjectProtocol?
    private var monitor: NWPathMonitor?
    private var generation = UUID()
    private var recovery = NetworkRecovery()

    isolated deinit { stop() }

    func start(_ receive: @escaping @MainActor (SystemEvent) -> Void) {
        stop()
        let generation = self.generation
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard self?.generation == generation else { return }
                receive(.didWake)
            }
        }
        let monitor = NWPathMonitor()
        self.monitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor in
                guard let self, self.generation == generation else { return }
                if self.recovery.update(satisfied) { receive(.networkChanged) }
            }
        }
        monitor.start(queue: DispatchQueue(label: "app.panecord.lifecycle"))
    }
    func stop() {
        generation = UUID()
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
        monitor?.cancel()
        monitor = nil
        recovery = NetworkRecovery()
    }
}

@MainActor
final class SessionLifecycle {
    private let source: any LifecycleSource
    private let debounce: @Sendable () async throws -> Void
    private var pending: Task<Void, Never>?
    private var generation = UUID()
    init(source: any LifecycleSource = MacLifecycleSource(), debounce: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(2)) }) {
        self.source = source
        self.debounce = debounce
    }
    isolated deinit { stop() }

    func start(_ forward: @escaping @MainActor (SystemEvent) -> Void) {
        stop()
        let generation = self.generation
        source.start { [weak self] event in
            guard let self, self.generation == generation else { return }
            self.pending?.cancel()
            let debounce = self.debounce
            self.pending = Task { [weak self] in
                do { try await debounce() } catch { return }
                guard let self, self.generation == generation, !Task.isCancelled else { return }
                forward(event)
            }
        }
    }
    func stop() {
        generation = UUID()
        pending?.cancel()
        pending = nil
        source.stop()
    }
}

/// Launch argument automation is compiled out of release and requires explicit mock mode.
enum MockDebugHooks {
    static var enabled: Bool {
        allows(mock: UserDefaults.standard.bool(forKey: "PaneCordMock") || ProcessInfo.processInfo.environment["PANECORD_MOCK"] == "1")
    }
    static func allows(mock: Bool) -> Bool {
        #if DEBUG
        mock
        #else
        false
        #endif
    }
}

struct NetworkRecovery {
    private var previous: Bool?
    mutating func update(_ satisfied: Bool) -> Bool {
        defer { previous = satisfied }
        return previous == false && satisfied
    }
}
