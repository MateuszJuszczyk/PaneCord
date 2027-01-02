import AppKit
import SwiftUI

public struct ReportProblemView: View {
    @Environment(\.accountSession) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var preview: String?
    @State private var copied = false

    static let form = URL(string: "https://github.com/MateuszJuszczyk/PaneCord/issues/new?template=bug.md")!

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(LocalizedString.string("report.detail")).fixedSize(horizontal: false, vertical: true)
            SheetScrollView(margin: 20) {
                if let preview {
                    Text(verbatim: preview)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ProgressView()
                }
            }
            HStack {
                Button(LocalizedString.string("common.done")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if copied { Text(LocalizedString.string("diagnostics.copied")) }
                Button(LocalizedString.string("report.open")) {
                    guard let preview, case let .open(url) = URLOpenPolicy.decide(Self.form) else { return }
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(preview, forType: .string)
                    if copied { NSWorkspace.shared.open(url) }
                }
                .disabled(preview == nil)
            }
        }
        .padding(20)
        .frame(minWidth: 520, minHeight: 320)
        .translucentWindow(level: .content)
        .task(id: session?.navigationAttempt) {
            copied = false
            preview = nil
            preview = await Diagnostics.preview(session: session)
        }
    }
}
