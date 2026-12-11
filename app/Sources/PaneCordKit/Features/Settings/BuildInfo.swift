import Foundation

/// Identity embedded in an app bundle. Missing or malformed metadata stays unknown.
struct BuildInfo {
    private let values: [String: Any]

    init(bundle: Bundle) {
        self.init(values: bundle.infoDictionary ?? [:])
    }

    init(values: [String: Any]) {
        self.values = values
    }

    var releaseVersion: String? {
        nonemptyString("PaneCordReleaseVersion") ?? nonemptyString("CFBundleShortVersionString")
    }

    var displayString: String {
        let version = releaseVersion
            .map { LocalizedString.string("settings.about.version", $0) }
            ?? LocalizedString.string("settings.about.developmentBuild")
        guard let revision = nonemptyString("PaneCordGitRevision"),
              (revision.count == 40 || revision.count == 64),
              revision.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              let dirty = values["PaneCordGitDirty"] as? Bool else {
            return LocalizedString.string("settings.about.revisionUnknown", version)
        }
        let configuration = nonemptyString("PaneCordBuildConfiguration")
        let number = nonemptyString("CFBundleVersion").map { "#\($0)" }
        let parts = [version, number, String(revision.prefix(12)), dirty ? LocalizedString.string("settings.about.modified") : nil, configuration]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    private func nonemptyString(_ key: String) -> String? {
        guard let value = values[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }
}
