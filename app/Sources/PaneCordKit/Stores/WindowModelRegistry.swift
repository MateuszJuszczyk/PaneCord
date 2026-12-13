import AppKit

/// Vends one `AppModel` per main window.
///
/// PaneCord has a single signed-in session (one gateway connection, one Rust core
/// client), so a second main window cannot show a different account: that would need a
/// per-window session. What it can do — and what the registry provides — is a second
/// model over the *same* service for the same account, with its own selection, scope,
/// timelines and search, while sharing the primary model's voice controller so both
/// windows still show the one call. The first window to appear owns the session's own
/// model; every later window gets a secondary one, recreated whenever the session
/// installs a different service (a new sign-in).
@MainActor
public final class WindowModelRegistry {
    public static let shared = WindowModelRegistry()

    private var primaryWindowID: UUID?
    private var secondaryModels: [UUID: AppModel] = [:]
    private weak var secondaryOwner: AppModel?

    func projections(for primary: AppModel) -> [AppModel] {
        guard secondaryOwner === primary else { return [primary] }
        return [primary] + secondaryModels.values
    }

    func readingChannel(for primary: AppModel, keyWindow: NSWindow? = NSApp?.isActive == true ? NSApp?.keyWindow : nil) -> Snowflake? {
        guard secondaryOwner === primary, let keyWindow else { return nil }
        if primaryWindowID != nil, primary.visibleReadWindow === keyWindow { return primary.selectedChannelID }
        return secondaryModels.values.first { $0.visibleReadWindow === keyWindow }?.selectedChannelID
    }

    init() {}

    /// The model for one window: the session's model for the first window, a secondary
    /// model sharing its service for every later one.
    public func model(for windowID: UUID, primary: AppModel, persistsAppearance: Bool = true) -> AppModel {
        if secondaryOwner !== primary {
            releaseSubscriptions()
            (primary.service as? CoreDiscordClient)?.setWindowVisible(true)
            secondaryOwner = primary
        }
        if primaryWindowID == nil, secondaryModels[windowID] == nil {
            primaryWindowID = windowID
            (primary.service as? CoreDiscordClient)?.setWindowVisible(true)
        }
        guard windowID != primaryWindowID else { return primary }
        if let existing = secondaryModels[windowID] {
            // The primary's router may have been installed after this secondary was made.
            existing.notificationAccountRouter = primary.notificationAccountRouter
            return existing
        }
        let service = (primary.service as? CoreDiscordClient)?.windowClient() ?? primary.service
        let model = AppModel(service: service, persistsAppearance: persistsAppearance,
                             persistsDrafts: primary.persistsDrafts, localStateDefaults: primary.localStateDefaults,
                             sharedVoice: primary.voice,
                             sharedSessionServices: (custom: primary.customPresence,
                                                     spotify: primary.spotifyPresence,
                                                     ipc: primary.richPresenceIPC),
                             sharedInbox: primary.inbox, sharedPulse: primary.pulse)
        model.isMemberListVisible = primary.isMemberListVisible
        model.restoredSelection = nil
        // The secondary model never gets AppSession's install step, which is where the
        // notification account-switch router is attached to the primary model. Copy it
        // so a notification stamped for another account still routes (or is ignored)
        // correctly from this window.
        model.notificationAccountRouter = primary.notificationAccountRouter
        secondaryModels[windowID] = model
        return model
    }

    private func releaseSubscriptions() {
        (secondaryOwner?.service as? CoreDiscordClient)?.setWindowVisible(false)
        for model in secondaryModels.values {
            model.retireWindow()
            (model.service as? CoreDiscordClient)?.releaseWindow()
        }
        secondaryModels.removeAll()
    }

    /// Releases every registered model, called at the end of a session (sign-out with
    /// windows still open) so no secondary model — or its client tasks — outlives it.
    func releaseAll(ownedBy primary: AppModel) {
        guard secondaryOwner === primary else { return }
        releaseAll()
    }

    public func releaseAll() {
        primaryWindowID = nil
        releaseSubscriptions()
        secondaryOwner = nil
    }

    /// Releases one window's registration. Closing the primary window frees the slot,
    /// so the next window to appear becomes the one showing the session model.
    public func release(_ windowID: UUID) {
        if primaryWindowID == windowID {
            primaryWindowID = nil
            (secondaryOwner?.service as? CoreDiscordClient)?.setWindowVisible(false)
        }
        if let model = secondaryModels.removeValue(forKey: windowID) {
            model.retireWindow()
            (model.service as? CoreDiscordClient)?.releaseWindow()
        }
    }
}
