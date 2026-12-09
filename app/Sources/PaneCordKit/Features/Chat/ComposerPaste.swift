import AppKit
import SwiftUI

/// What ⌘V should attach instead of typing: copied files, or a copied picture.
enum ComposerPaste {
    enum Content: Equatable {
        case files([URL])
        case image(Data, fileExtension: String)
    }

    /// Nil means the pasteboard is text, which the field pastes as usual.
    static func content(of pasteboard: NSPasteboard) -> Content? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty {
            return .files(urls)
        }
        // Text wins, except the address a browser adds beside a copied picture.
        if let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            let isAddress = !text.contains(where: \.isWhitespace)
                && ["http", "https"].contains(URL(string: text)?.scheme?.lowercased() ?? "")
            if !isAddress { return nil }
        }
        if let png = pasteboard.data(forType: .png) { return .image(png, fileExtension: "png") }
        if let jpeg = pasteboard.data(forType: NSPasteboard.PasteboardType("public.jpeg")) {
            return .image(jpeg, fileExtension: "jpg")
        }
        if let tiff = pasteboard.data(forType: .tiff),
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            return .image(png, fileExtension: "png")
        }
        return nil
    }

    /// Writes a pasted picture where it can be staged like any file. The caller removes the
    /// returned file's folder once it has been read.
    static func temporaryFile(_ data: Data, fileExtension: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "app.panecord.paste-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "image.\(fileExtension)")
        try data.write(to: file)
        return file
    }
}

/// Catches ⌘V while the composer has focus: the native text field only ever pastes text.
struct ComposerPasteMonitor: NSViewRepresentable {
    var isActive: Bool
    var paste: (ComposerPaste.Content) -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.isActive = isActive
        view.paste = paste
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.remove() }

    final class MonitorView: NSView {
        var isActive = false
        var paste: (ComposerPaste.Content) -> Void = { _ in }
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            remove()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, isActive, event.window === window,
                      event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
                      event.charactersIgnoringModifiers?.lowercased() == "v",
                      let content = ComposerPaste.content(of: .general) else { return event }
                paste(content)
                return nil
            }
        }

        func remove() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
