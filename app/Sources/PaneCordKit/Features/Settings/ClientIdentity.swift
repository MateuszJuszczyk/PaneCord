import PaneCordCore

/// Records whether the main window is focused, for the `client_app_state` every request
/// reports. Called on app activation changes.
public func setClientFocused(_ focused: Bool) {
    PaneCordCore.setClientFocused(focused: focused)
}

/// What PaneCord tells Discord about itself, as the About pane shows it.
///
/// The values come from the core, which reads them from the machine once per launch, so the
/// pane shows the same identity the Gateway and every REST request carry rather than a
/// second reading taken here.
struct ClientIdentity: Equatable {
    let os: String
    let browser: String
    let clientVersion: String
    let osArch: String
    let systemLocale: String
    let launchID: String
    /// The presented profile's version; a stored token issued under another one is
    /// not presented as this profile (see `AppSession`).
    let profileVersion: UInt32

    init(_ view: ClientIdentityView) {
        self.os = view.os
        self.browser = view.browser
        self.clientVersion = view.clientVersion
        self.osArch = view.osArch
        self.systemLocale = view.systemLocale
        self.launchID = view.launchId
        self.profileVersion = view.profileVersion
    }

    /// The machine, not the launch: `Mac OS X · arm64 · en-US`.
    var machineString: String {
        [os, osArch, systemLocale].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The launch id shortened the way a revision is, because the whole UUID says nothing
    /// more to a reader and the pane is narrow.
    var launchString: String {
        String(launchID.prefix(8))
    }
}
