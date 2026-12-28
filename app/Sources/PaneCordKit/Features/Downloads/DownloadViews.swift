import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The Downloads window: what is arriving and what already did.
public struct DownloadsView: View {
    @State private var center = DownloadCenter.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public static let windowID = "downloads"

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if center.downloads.isEmpty {
                    ContentUnavailableView(LocalizedString.string("downloads.empty"), systemImage: "arrow.down.circle",
                                           description: Text(LocalizedString.string("downloads.emptyDetail")))
                        .transition(.opacity)
                } else {
                    List(center.downloads) { download in
                        DownloadRow(download: download, center: center)
                    }
                    .listStyle(.inset)
                    .scrollContentBackground(.hidden)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Spacer()
                Button(LocalizedString.string("downloads.clear")) { center.clearInactive() }
                    .disabled(center.downloads.allSatisfy(\.state.isRunning))
            }
            .padding(10)
        }
        .animation(reduceMotion ? nil : .paneStandard, value: center.downloads.map(\.id))
        .frame(minWidth: 360, minHeight: 260)
        .translucentWindow(level: .content)
    }
}

private struct DownloadRow: View {
    let download: Download
    let center: DownloadCenter

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(for: UTType(filenameExtension: download.destination.pathExtension) ?? .data))
                .resizable().frame(width: 28, height: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(download.filename).lineLimit(1).truncationMode(.middle)
                // Both lines have the same height, so finishing does not move the rows.
                ZStack(alignment: .leading) {
                    if download.state.isRunning {
                        ProgressView(value: download.fraction).progressViewStyle(.linear)
                            .transition(.opacity)
                    } else {
                        Text(detail).font(.caption)
                            .foregroundStyle(download.state == .failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                            .transition(.opacity)
                    }
                }
                .paneMotion(value: download.state.isRunning, duration: 0.15)
                .frame(height: 14)
            }
            Spacer(minLength: 8)
            switch download.state {
            case .running:
                button("xmark.circle", "downloads.cancel") { center.cancel(download.id) }
            case .finished:
                button("magnifyingglass.circle", "downloads.showInFinder") { center.reveal(download) }
            case .failed, .cancelled:
                if download.source != nil {
                    button("arrow.clockwise.circle", "common.retry") { retry() }
                }
            }
        }
        .padding(.vertical, 4)
        .paneMotion(value: phaseKey, duration: 0.15)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if download.state == .finished { center.open(download) } }
        .contextMenu {
            if download.state == .finished {
                Button(LocalizedString.string("downloads.open")) { center.open(download) }
                Button(LocalizedString.string("downloads.showInFinder")) { center.reveal(download) }
            }
            Button(LocalizedString.string("downloads.remove")) { center.remove(download.id) }
        }
    }

    private func retry() {
        guard download.chosenByUser else { center.retry(download.id); return }
        let panel = NSSavePanel()
        panel.directoryURL = download.destination.deletingLastPathComponent()
        panel.nameFieldStringValue = download.filename
        panel.begin { response in
            guard response == .OK, let target = panel.url else { return }
            // The row may already have disappeared during an account switch.
            center.retry(download.id, confirmedDestination: target)
        }
    }

    /// The coarse state, so the trailing action crossfades on state changes only, not on
    /// every progress tick.
    private var phaseKey: String {
        switch download.state {
        case .running: "running"
        case .finished: "finished"
        case .failed: "failed"
        case .cancelled: "cancelled"
        }
    }

    private var detail: String {
        switch download.state {
        case .running: ""
        case .finished: download.date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened,
                                                     locale: Locale(identifier: LocalizationStore.shared.language ?? Locale.current.identifier)))
        case .failed: LocalizedString.string("downloads.failed")
        case .cancelled: LocalizedString.string("downloads.cancelled")
        }
    }

    private func button(_ symbol: String, _ key: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 17)) }
            .buttonStyle(.borderless)
            .transition(.opacity)
            .help(LocalizedString.string(key))
            .accessibilityLabel(LocalizedString.string(key))
    }
}

/// The button on a file card: download, then progress with cancel, then Show in Finder.
/// One fixed size, so the card never shifts.
struct DownloadButton: View {
    let url: URL?
    let filename: String
    let start: () -> Void
    @State private var center = DownloadCenter.shared

    /// The coarse state, so icon swaps crossfade on transitions only, not progress ticks.
    private var phaseKey: String {
        switch url.flatMap(center.latest(for:))?.state {
        case .running: "running"
        case .finished: "finished"
        case .failed: "failed"
        case .cancelled: "cancelled"
        case nil: "idle"
        }
    }

    var body: some View {
        let download = url.flatMap(center.latest(for:))
        ZStack {
            switch download?.state {
            case .running:
                Button { if let download { center.cancel(download.id) } } label: {
                    ZStack {
                        ProgressView(value: download?.fraction).progressViewStyle(.circular).controlSize(.small)
                        Image(systemName: "xmark").font(.system(size: 7, weight: .bold))
                    }
                }
                .help(LocalizedString.string("downloads.cancel"))
                .accessibilityLabel(LocalizedString.string("downloads.cancel"))
                .transition(.opacity)
            case .finished:
                Button { if let download { center.reveal(download) } } label: {
                    Image(systemName: "magnifyingglass.circle").font(.system(size: 18))
                }
                .help(LocalizedString.string("downloads.showInFinder"))
                .accessibilityLabel(LocalizedString.string("downloads.showInFinder"))
                .transition(.opacity)
            default:
                Button(action: start) { Image(systemName: "arrow.down.circle").font(.system(size: 18)) }
                    .disabled(url == nil)
                    .help(LocalizedString.string("chat.attachment.download", filename))
                    .accessibilityLabel(LocalizedString.string("chat.attachment.download", filename))
                    .transition(.opacity)
            }
        }
        .buttonStyle(.borderless)
        .paneMotion(value: phaseKey, duration: 0.15)
        .frame(width: 24, height: 24)
    }
}

extension View {
    /// Copy Image, Save Attachment and Save As on anything that shows a downloadable file.
    func attachmentMenu(_ url: URL?, filename: String, isImage: Bool) -> some View {
        contextMenu {
            if let url, MediaPipeline.allowed(url) {
                if isImage {
                    Button(LocalizedString.string("chat.media.copyImage")) {
                        AttachmentActions.copy(url, owner: MediaPipeline.shared.sessionID)
                    }
                }
                Button(LocalizedString.string("downloads.saveAttachment")) {
                    AttachmentActions.save(url, filename: filename, owner: MediaPipeline.shared.sessionID)
                }
                Button(LocalizedString.string("downloads.saveAs")) {
                    AttachmentActions.saveAs(url, filename: filename, owner: MediaPipeline.shared.sessionID)
                }
            }
        }
    }
}
