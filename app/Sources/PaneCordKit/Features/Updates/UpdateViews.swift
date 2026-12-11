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
                    ScrollView {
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
            HStack {
                Spacer()
                Button(LocalizedString.string("common.done")) { dismiss() }.keyboardShortcut(.cancelAction)
                if case .available(let release) = checker.state {
                    Button(LocalizedString.string("updates.download")) {
                        NSWorkspace.shared.open(release.download ?? release.page)
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 460)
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
