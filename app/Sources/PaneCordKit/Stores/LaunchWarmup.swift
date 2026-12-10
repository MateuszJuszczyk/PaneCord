import Foundation

/// Process-wide work the app starts once at launch, kept off the first paint.
public enum LaunchWarmup {
    /// Installs the memory-pressure trim and decodes the Twemoji pack on a utility task.
    @MainActor public static func start() {
        ChatRenderCaches.installMemoryPressureHandler()
        Task.detached(priority: .utility) { await Twemoji.prewarm() }
    }
}
