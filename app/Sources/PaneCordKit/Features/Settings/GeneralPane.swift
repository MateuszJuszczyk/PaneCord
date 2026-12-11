import AppKit
import SwiftUI

/// Settings for the app itself rather than the account.
struct GeneralPane: View {
    var body: some View {
        Form {
            MenuBarSection()
            UpdatesSection()
        }
        .formStyle(.grouped)
    }
}

private struct MenuBarSection: View {
    @AppStorage(MenuBarItem.key) private var enabled = false

    var body: some View {
        Section(LocalizedString.string("menubar.section")) {
            Toggle(LocalizedString.string("menubar.toggle"), isOn: $enabled)
            Text(LocalizedString.string("menubar.detail"))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct UpdatesSection: View {
    @AppStorage(UpdateChecker.automaticKey) private var automatic = true
    @State private var checker = UpdateChecker.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Section(LocalizedString.string("updates.title")) {
            if checker.updatesEnabled {
                checks
            } else {
                // A build packaged without update checks never contacts GitHub.
                Text(LocalizedString.string("updates.unavailable")).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var checks: some View {
        Toggle(LocalizedString.string("updates.automatic"), isOn: $automatic)
        LabeledContent {
            if case .available(let release) = checker.state {
                Button(LocalizedString.string("updates.download")) {
                    NSWorkspace.shared.open(release.download ?? release.page)
                }
            }
            Button(LocalizedString.string("updates.checkNow")) { Task { await checker.check() } }
                .disabled(checker.state == .checking)
        } label: {
            Text(status).contentTransition(.opacity)
        }
        .animation(reduceMotion ? nil : .paneStandard, value: checker.state)
        Text(LocalizedString.string("updates.privacy"))
            .font(.caption).foregroundStyle(.secondary)
    }

    private var status: String {
        let version = checker.currentVersion ?? LocalizedString.string("settings.about.developmentBuild")
        return switch checker.state {
        case .idle: checker.currentVersion.map { LocalizedString.string("settings.about.version", $0) } ?? version
        case .checking: LocalizedString.string("updates.checking")
        case .upToDate: LocalizedString.string("updates.upToDate", version)
        case .noReleases: LocalizedString.string("updates.noReleases")
        case .unavailable: LocalizedString.string("updates.unavailable")
        case .failed: LocalizedString.string("updates.failed")
        case .available(let release): LocalizedString.string("updates.banner", release.version)
        }
    }
}
