import AppKit
import SwiftUI

/// The row above the chat when a newer release exists.
struct UpdateBanner: View {
    @State private var checker = UpdateChecker.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if let release = checker.banner {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(.tint).accessibilityHidden(true)
                    Text(LocalizedString.string("updates.banner", release.version)).font(.callout)
                    Button(LocalizedString.string("updates.details")) { checker.isPresented = true }
                        .buttonStyle(.link).font(.callout)
                    Button(LocalizedString.string("updates.later")) { checker.dismissBanner() }
                        .buttonStyle(.link).font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(8).background(.bar)
                .transition(.paneBanner)
            }
        }
        .animation(reduceMotion ? nil : .paneStandard, value: checker.banner)
    }
}

/// The result of a check: checking, up to date, a new release with its notes, or a failure.
/// Every state has the same width and the notes area a fixed height, so the sheet does not
/// jump when the answer arrives.
struct UpdateSheet: View {
    let checker: UpdateChecker
    var installer = UpdateInstaller.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline).contentTransition(.opacity)
            ZStack(alignment: .topLeading) {
                switch checker.state {
                case .idle, .checking:
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                case .upToDate:
                    message(LocalizedString.string("updates.upToDate", checker.currentVersion ?? LocalizedString.string("settings.about.developmentBuild")))
                case .noReleases:
                    message(LocalizedString.string("updates.noReleases"))
                case .unavailable:
                    message(LocalizedString.string("updates.unavailable"))
                case .failed:
                    message(LocalizedString.string("updates.failed"))
                case .available(let release):
                    SheetScrollView(margin: 20) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(release.name).font(.title3.weight(.semibold))
                            Text(Self.notes(release.notes)).font(.callout).textSelection(.enabled)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(height: 220)
            .animation(reduceMotion ? nil : .paneStandard, value: checker.state)
            if case .available(let release) = checker.state {
                if installer.canInstall(release) {
                    progress(installer.phase(for: release))
                } else {
                    Text(LocalizedString.string("updates.manual")).font(.callout).textSelection(.enabled)
                }
            }
            HStack {
                Spacer()
                Button(LocalizedString.string("common.done")) { dismiss() }.keyboardShortcut(.cancelAction)
                if case .available(let release) = checker.state {
                    if installer.canInstall(release) {
                        installButtons(release)
                    } else {
                        browserButton(release).keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    @ViewBuilder private func progress(_ phase: UpdateInstaller.Phase) -> some View {
        switch phase {
        case .idle:
            EmptyView()
        case .downloading(let fraction):
            ProgressView(value: fraction) { Text(LocalizedString.string("updates.downloading")).font(.callout) }
        case .verifying:
            busy(LocalizedString.string("updates.verifying"))
        case .ready:
            Label(LocalizedString.string("updates.ready"), systemImage: "checkmark.shield").font(.callout)
        case .installing:
            busy(LocalizedString.string("updates.installing"))
        case .failed(let failure):
            Label(Self.message(failure), systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func busy(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).font(.callout)
        }
    }

    private static func message(_ failure: UpdateInstaller.Failure) -> String {
        switch failure {
        case .download: LocalizedString.string("updates.error.download")
        case .checksum: LocalizedString.string("updates.error.checksum")
        case .signature: LocalizedString.string("updates.error.signature")
        case .install: LocalizedString.string("updates.error.install")
        }
    }

    @ViewBuilder private func installButtons(_ release: AppRelease) -> some View {
        switch installer.phase(for: release) {
        case .idle:
            Button(LocalizedString.string("updates.install")) { installer.download(release) }
                .keyboardShortcut(.defaultAction)
        case .downloading, .verifying:
            Button(LocalizedString.string("updates.cancelDownload")) { installer.cancel() }
        case .ready:
            Button(LocalizedString.string("updates.restart")) { Task { await installer.installAndRestart() } }
                .keyboardShortcut(.defaultAction)
        case .installing:
            EmptyView()
        case .failed:
            browserButton(release)
            Button(LocalizedString.string("updates.install")) { installer.download(release) }
                .keyboardShortcut(.defaultAction)
        }
    }

    private func browserButton(_ release: AppRelease) -> some View {
        Button(LocalizedString.string("updates.download")) {
            NSWorkspace.shared.open(release.download ?? release.page)
            dismiss()
        }
    }

    private var title: String {
        if case .available(let release) = checker.state { return LocalizedString.string("updates.banner", release.version) }
        return LocalizedString.string("updates.title")
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Release notes are Markdown from GitHub; only inline styling is rendered.
    static func notes(_ markdown: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(markdown)
    }
}

extension View {
    /// Presents the update check's result, and runs the automatic daily check.
    public func updateSheet() -> some View { modifier(UpdateSheetModifier()) }
}

private struct UpdateSheetModifier: ViewModifier {
    @State private var checker = UpdateChecker.shared

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Binding(get: { checker.isPresented }, set: { checker.isPresented = $0 })) {
                UpdateSheet(checker: checker)
            }
            .task { await checker.checkIfDue() }
    }
}
