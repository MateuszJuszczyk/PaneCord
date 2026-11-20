import PaneCordCore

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

    init(_ view: ClientIdentityView) {
        self.os = view.os
        self.browser = view.browser
        self.clientVersion = view.clientVersion
        self.osArch = view.osArch
        self.systemLocale = view.systemLocale
        self.launchID = view.launchId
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
