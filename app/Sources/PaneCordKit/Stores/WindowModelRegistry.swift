import Foundation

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
    private var secondaryServiceID: ObjectIdentifier?

    init() {}

    /// The model for one window: the session's model for the first window, a secondary
    /// model sharing its service for every later one.
    public func model(for windowID: UUID, primary: AppModel, persistsAppearance: Bool = true) -> AppModel {
        if primaryWindowID == nil {
            primaryWindowID = windowID
        }
        guard windowID != primaryWindowID else { return primary }
        let serviceID = ObjectIdentifier(primary.service as AnyObject)
        if secondaryServiceID != serviceID {
            secondaryModels.removeAll()
            secondaryServiceID = serviceID
        }
        if let existing = secondaryModels[windowID] {
            return existing
        }
        let model = AppModel(service: primary.service, persistsAppearance: persistsAppearance,
                             sharedVoice: primary.voice)
        model.isMemberListVisible = primary.isMemberListVisible
        model.restoredSelection = nil
        secondaryModels[windowID] = model
        return model
    }

    /// Releases one window's registration. Closing the primary window frees the slot,
    /// so the next window to appear becomes the one showing the session model.
    public func release(_ windowID: UUID) {
        if primaryWindowID == windowID {
            primaryWindowID = nil
        }
        secondaryModels[windowID] = nil
        if secondaryModels.isEmpty {
            secondaryServiceID = nil
        }
    }
}
