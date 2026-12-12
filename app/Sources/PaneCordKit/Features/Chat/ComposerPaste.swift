import AppKit
import ImageIO
import UniformTypeIdentifiers
import SwiftUI

/// What ⌘V should attach instead of typing: copied files, or a copied picture.
enum ComposerPaste {
    /// Pixel ceiling for a pasted picture converted here. The dimensions are read from
    /// the image header before any full decode, so a hostile or accidental giant TIFF
    /// cannot force a huge decode (and PNG re-encode) inside the key-event handler.
    static let maximumImagePixels = 16_777_216

    static func exceedsPixelBudget(width: Int, height: Int) -> Bool {
        width <= 0 || height <= 0 || width > maximumImagePixels / height
    }

    /// Header dimensions without decoding the pixels, or nil when unreadable.
    static func imageDimensions(_ data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height)
    }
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
        if let tiff = pasteboard.data(forType: .tiff) { return .image(tiff, fileExtension: "tiff") }
        return nil
    }

    /// Serialize large conversions across windows to bound peak decoded memory.
    actor ImageWriter {
        static let shared = ImageWriter()

        func prepare(_ data: Data, fileExtension: String, limit: Int) throws -> URL {
            try Task.checkCancellation()
            let tiff = fileExtension == "tiff"
            guard data.count <= (tiff ? 80 * 1024 * 1024 : limit) else { throw AttachmentDraftStore.Failure.fileTooLarge }
            guard let dimensions = imageDimensions(data) else { throw AttachmentDraftStore.Failure.unreadable }
            guard !exceedsPixelBudget(width: dimensions.width, height: dimensions.height) else {
                throw AttachmentDraftStore.Failure.fileTooLarge
            }
            if !tiff { return try temporaryFile(data, fileExtension: fileExtension) }
            let png = NSMutableData()
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)
            else { throw AttachmentDraftStore.Failure.unreadable }
            try Task.checkCancellation()
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw AttachmentDraftStore.Failure.unreadable }
            guard png.length <= limit else { throw AttachmentDraftStore.Failure.fileTooLarge }
            try Task.checkCancellation()
            return try temporaryFile(png as Data, fileExtension: "png")
        }
    }

    /// Writes a pasted picture where it can be staged like any file. The caller removes the
    /// returned file's folder once it has been read. On failure the folder created for
    /// this paste is removed again — the caller never learns its path to clean up.
    static func temporaryFile(_ data: Data, fileExtension: String,
                              write: (Data, URL) throws -> Void = { try PrivateCacheFile.write($0, to: $1, options: []) }) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "app.panecord.paste-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        do {
            let file = folder.appending(path: "image.\(fileExtension)")
            try write(data, file)
            return file
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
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
                guard let self, acceptsPaste(in: event.window),
                      event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
                      event.charactersIgnoringModifiers?.lowercased() == "v",
                      let content = ComposerPaste.content(of: .general) else { return event }
                paste(content)
                return nil
            }
        }

        func acceptsPaste(in target: NSWindow?) -> Bool {
            guard isActive, monitor != nil, let target else { return false }
            return window === target
        }

        func remove() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
