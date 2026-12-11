import ImageIO
import AppKit
import Foundation
import Testing
@testable import PaneCordKit

private actor HeldAttachmentLoader {
    var continuation: CheckedContinuation<Data, Never>?
    var waiting = false
    var entered: CheckedContinuation<Void, Never>?
    func waitForLoad() async {
        if waiting { return }
        await withCheckedContinuation { entered = $0 }
    }
    func load() async -> Data {
        waiting = true
        entered?.resume(); entered = nil
        return await withCheckedContinuation { continuation = $0 }
    }
    func release() { continuation?.resume(returning: Data([1])); continuation = nil }
}

@Test @MainActor func pasteAttachmentDraftRejectsStaleCompletion() async {
    let held = HeldAttachmentLoader()
    let store = AttachmentDraftStore(loader: { _, _ in await held.load() })
    store.selectChannel("one")
    let task = Task { await store.stage([URL(fileURLWithPath: "/tmp/held")]) }
    await held.waitForLoad()
    store.selectChannel("two")
    await held.release()
    await task.value
    #expect(store.attachments.isEmpty)
    #expect(store.channelID == "two")
    #expect(!store.isLoading)
}

@Test @MainActor func attachmentDraftLimitsDuplicatesAndRemoval() async {
    let store = AttachmentDraftStore(loader: { url, _ in
        Data(repeating: 1, count: url.lastPathComponent == "large" ? 8 * 1024 * 1024 : 1)
    })
    store.selectChannel("one")
    let url = URL(fileURLWithPath: "/tmp/large")
    await store.stage([url, url])
    #expect(store.failure == .duplicate)
    #expect(store.totalBytes == 8 * 1024 * 1024)
    let id = store.attachments[0].id
    store.remove(id: id)
    #expect(store.attachments.isEmpty)
    await store.stage([url])
    #expect(store.attachments[0].id != id)
    await store.stage([URL(fileURLWithPath: "/tmp/other-large")]) // one byte
    #expect(store.totalBytes == 8 * 1024 * 1024 + 1)
    store.clear()
    #expect(store.totalBytes == 0)
    let urls = (0..<11).map { URL(fileURLWithPath: "/tmp/\($0)") }
    await store.stage(urls)
    #expect(store.attachments.count == 10)
    #expect(store.failure == .tooManyFiles)
}

@Test @MainActor func attachmentDraftRejectsAggregateOverflow() async {
    let store = AttachmentDraftStore(loader: { _, _ in Data(count: 5 * 1024 * 1024) })
    store.selectChannel("one")
    await store.stage([URL(fileURLWithPath: "/tmp/a"), URL(fileURLWithPath: "/tmp/b")])
    #expect(store.attachments.count == 1)
    #expect(store.failure == .totalTooLarge)
}

@Test func attachmentFileReadEnforcesLimitAndBalancesScope() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("fixture")
    try Data(repeating: 7, count: 65_537).write(to: url)
    var starts = 0
    var stops = 0
    let start: (URL) -> Bool = { supplied in #expect(supplied == url); starts += 1; return true }
    let stop: (URL) -> Void = { supplied in #expect(supplied == url); stops += 1 }
    let data = try AttachmentDraftStore.readFile(url, limit: 65_537, startAccess: start, stopAccess: stop)
    #expect(data.count == 65_537)
    #expect(throws: AttachmentDraftStore.Failure.fileTooLarge) {
        try AttachmentDraftStore.readFile(url, limit: 65_536, startAccess: start, stopAccess: stop)
    }
    #expect(starts == 2 && stops == 2)
    _ = try AttachmentDraftStore.readFile(url, limit: 65_537, startAccess: { _ in false }, stopAccess: { _ in Issue.record("Unbalanced scope") })
    let missing = directory.appendingPathComponent("missing")
    #expect(throws: AttachmentDraftStore.Failure.unreadable) {
        try AttachmentDraftStore.readFile(missing, limit: 1, startAccess: { _ in true }, stopAccess: { _ in stops += 1 })
    }
    #expect(stops == 3)
    #expect(throws: AttachmentDraftStore.Failure.unreadable) {
        try AttachmentDraftStore.readFile(directory, limit: 1, startAccess: { _ in true }, stopAccess: { _ in stops += 1 })
    }
    #expect(stops == 4)
}

@Test @MainActor func pasteAttachmentDraftClearAndRemovalInvalidateHeldLoads() async {
    for remove in [false, true] {
        let held = HeldAttachmentLoader()
        let store = AttachmentDraftStore(loader: { url, _ in
            if url.lastPathComponent == "held" { return await held.load() }
            return Data([2])
        })
        store.selectChannel("one")
        await store.stage([URL(fileURLWithPath: "/tmp/existing")])
        let id = store.attachments[0].id
        let task = Task { await store.stage([URL(fileURLWithPath: "/tmp/held")]) }
        await held.waitForLoad()
        if remove { store.remove(id: id) } else { store.clear() }
        await held.release()
        await task.value
        #expect(store.attachments.isEmpty)
        #expect(store.failure == nil)
    }
}

@Test @MainActor func spoilerToggleRenamesTheOutgoingFileOnly() async {
    let store = AttachmentDraftStore(loader: { _, _ in Data([1]) })
    store.selectChannel("one")
    await store.stage([URL(fileURLWithPath: "/tmp/cat.png"), URL(fileURLWithPath: "/tmp/SPOILER_dog.png")])
    let cat = store.attachments[0]
    let dog = store.attachments[1]
    #expect(!cat.isSpoiler && dog.isSpoiler)
    store.setSpoiler(true, for: cat.id)
    #expect(store.attachments[0].filename == "SPOILER_cat.png")
    #expect(store.attachments[0].id == cat.id)
    // Marking twice does not stack prefixes.
    store.setSpoiler(true, for: cat.id)
    #expect(store.attachments[0].filename == "SPOILER_cat.png")
    store.setSpoiler(false, for: cat.id)
    store.setSpoiler(false, for: dog.id)
    #expect(store.attachments.map(\.filename) == ["cat.png", "dog.png"])
    // The source stays registered, so staging the same file again is still a duplicate.
    await store.stage([URL(fileURLWithPath: "/tmp/cat.png")])
    #expect(store.failure == .duplicate)
}

@Test func spoilerPrefixRespectsTheFilenameLimit() {
    let long = String(repeating: "a", count: 250) + ".png"
    let file = StagedAttachment(filename: long, data: Data())
    #expect(file.settingSpoiler(true).filename == long)
}

/// A loader that can hold several loads at once, unlike the single-slot fixture above.
private actor MultiHeldLoader {
    private var continuations: [CheckedContinuation<Data, Never>] = []
    private var entered: CheckedContinuation<Void, Never>?
    private var observed = 0
    func waitForLoad() async {
        observed += 1
        if continuations.count >= observed { return }
        await withCheckedContinuation { entered = $0 }
    }
    func load() async -> Data {
        await withCheckedContinuation { continuations.append($0); entered?.resume(); entered = nil }
    }
    func releaseAll() {
        continuations.forEach { $0.resume(returning: Data([1])) }
        continuations = []
    }
}

@Test @MainActor func aSecondQuickPasteSupersedesTheFirst() async {
    let held = MultiHeldLoader()
    let store = AttachmentDraftStore(loader: { _, _ in await held.load() })
    store.selectChannel("one")
    let first = Task { await store.stage([URL(fileURLWithPath: "/tmp/first")]) }
    await held.waitForLoad()
    let second = Task { await store.stage([URL(fileURLWithPath: "/tmp/second")]) }
    await held.waitForLoad()
    await held.releaseAll()
    await first.value
    await second.value
    // Only the surviving paste lands; the superseded one leaves nothing behind.
    #expect(store.attachments.map(\.filename) == ["second"])
    #expect(!store.isLoading)
}

@Test @MainActor func aPasteWriteFailureIsReportedToTheComposer() {
    let store = AttachmentDraftStore()
    store.selectChannel("one")
    store.reportFailure(.unreadable)
    #expect(store.failure == .unreadable)
}

@Test func pastedImagePixelBudgetIsCheckedBeforeDecoding() throws {
    #expect(ComposerPaste.exceedsPixelBudget(width: 0, height: 10))
    #expect(ComposerPaste.exceedsPixelBudget(width: 10, height: 0))
    #expect(!ComposerPaste.exceedsPixelBudget(width: 4096, height: 4096))
    #expect(ComposerPaste.exceedsPixelBudget(width: 8192, height: 8192))

    // Header dimensions come back without decoding: a tiny real PNG reports 2x2.
    let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32))
    let png = try #require(rep.representation(using: .png, properties: [:]))
    #expect(ComposerPaste.imageDimensions(png)?.width == 2)
    #expect(ComposerPaste.imageDimensions(png)?.height == 2)
    #expect(ComposerPaste.imageDimensions(Data([0x00, 0x01])) == nil)
}

@Test func pasteCleansUpPartialAndFailedWrites() throws {
    for partial in [true, false] {
        var folder: URL?
        do {
            _ = try ComposerPaste.temporaryFile(Data([1, 2]), fileExtension: "png") { bytes, url in
                folder = url.deletingLastPathComponent()
                if partial { try bytes.prefix(1).write(to: url) }
                throw CocoaError(.fileWriteOutOfSpace)
            }
            Issue.record("Expected a failed write")
        } catch {
            #expect((error as? CocoaError)?.code == .fileWriteOutOfSpace)
        }
        let directory = try #require(folder)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }
}

@Test func pasteConvertsLargeTIFFOffMainActor() async throws {
    let source = try #require(CGContext(data: nil, width: 3840, height: 2160, bitsPerComponent: 8,
                                        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let image = try #require(source.makeImage())
    let buffer = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(buffer, "public.tiff" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    let bytes = buffer as Data
    let start = ContinuousClock.now
    let file = try await ComposerPaste.ImageWriter.shared.prepare(bytes, fileExtension: "tiff", limit: 8 * 1024 * 1024)
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    print("Paste 3840x2160 TIFF to PNG with write: \(start.duration(to: .now))")
    #expect(file.pathExtension == "png")
    let png = try Data(contentsOf: file)
    #expect(ComposerPaste.imageDimensions(png)?.width == 3840)
    #expect(ComposerPaste.imageDimensions(png)?.height == 2160)
    #expect(ComposerPaste.exceedsPixelBudget(width: Int.max, height: Int.max))
}
