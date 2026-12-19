import AppKit
import Foundation
import Testing
@testable import PaneCordKit

private let source = URL(string: "https://cdn.discordapp.com/attachments/1/2/report.pdf?ex=1&hm=2")!

private func scratch() throws -> (folder: URL, defaults: UserDefaults, name: String) {
    let name = "PaneCordTests.downloads.\(UUID().uuidString)"
    let folder = FileManager.default.temporaryDirectory.appending(path: name)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return (folder, UserDefaults(suiteName: name)!, name)
}

private func discard(_ scratch: (folder: URL, defaults: UserDefaults, name: String)) {
    try? FileManager.default.removeItem(at: scratch.folder)
    scratch.defaults.removePersistentDomain(forName: scratch.name)
}

/// Writes `contents` after reporting half of it.
private func writing(_ contents: String) -> DownloadCenter.Transfer {
    { _, staging, progress in
        progress(Int64(contents.utf8.count / 2), Int64(contents.utf8.count))
        try Data(contents.utf8).write(to: staging)
    }
}

@Test func attachmentNamesCannotLeaveTheDownloadsFolder() {
    #expect(DownloadCenter.safeName("report.pdf") == "report.pdf")
    #expect(DownloadCenter.safeName("../../.zshrc") == "_.._.zshrc")
    #expect(DownloadCenter.safeName(".hidden") == "hidden")
    #expect(DownloadCenter.safeName("a:b/c") == "a_b_c")
    #expect(DownloadCenter.safeName("photo\u{202E}gpj.exe") == "photogpj.exe")
    #expect(DownloadCenter.safeName(" ... ") == "attachment")
    let long = DownloadCenter.safeName(String(repeating: "ż", count: 300) + ".png")
    #expect(long.utf8.count <= 204 && long.hasSuffix(".png"))
}

@MainActor @Test func savingNeverOverwritesAndIsRemembered() async throws {
    let place = try scratch()
    defer { discard(place) }
    let toasts = ToastCenter()
    try Data("old".utf8).write(to: place.folder.appending(path: "report.pdf"))
    let center = DownloadCenter(defaults: place.defaults, folder: place.folder, toasts: toasts, transfer: writing("new bytes"))
    let id = center.save(source, filename: "report.pdf")
    #expect(center.downloads.first?.state.isRunning == true)
    await center.wait(id)
    let download = try #require(center.downloads.first)
    #expect(download.state == .finished)
    #expect(download.destination.lastPathComponent == "report 2.pdf")
    #expect(try String(contentsOf: download.destination, encoding: .utf8) == "new bytes")
    #expect(try String(contentsOf: place.folder.appending(path: "report.pdf"), encoding: .utf8) == "old")
    let quarantine = try download.destination.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties
    #expect(quarantine != nil, "a downloaded file is marked for Gatekeeper")
    #expect(toasts.visible.map(\.kind) == [.success])
    #expect(center.latest(for: source)?.id == id)

    let history = DownloadCenter(defaults: place.defaults, folder: place.folder, toasts: toasts, transfer: writing(""))
    #expect(history.downloads.map(\.filename) == ["report 2.pdf"])
    #expect(history.downloads.first?.source == nil, "signed addresses are not stored")
    history.clearInactive()
    #expect(DownloadCenter(defaults: place.defaults, folder: place.folder, toasts: toasts, transfer: writing("")).downloads.isEmpty)
    #expect(FileManager.default.fileExists(atPath: download.destination.path), "clearing the list keeps the file")
}

@MainActor @Test func saveAsReplacesTheChosenFile() async throws {
    let place = try scratch()
    defer { discard(place) }
    let target = place.folder.appending(path: "chosen.pdf")
    try Data("old".utf8).write(to: target)
    let center = DownloadCenter(defaults: place.defaults, folder: place.folder, toasts: ToastCenter(), transfer: writing("new"))
    await center.wait(center.save(source, to: target))
    #expect(try String(contentsOf: target, encoding: .utf8) == "new")
}

@MainActor @Test func aFailedDownloadLeavesNoFileAndCanBeRetried() async throws {
    let place = try scratch()
    defer { discard(place) }
    let attempts = Attempts()
    let toasts = ToastCenter()
    let center = DownloadCenter(defaults: place.defaults, folder: place.folder, toasts: toasts) { _, staging, _ in
        try Data("part".utf8).write(to: staging)
        if attempts.next() == 1 { throw URLError(.networkConnectionLost) }
    }
    let id = center.save(source, filename: "report.pdf")
    await center.wait(id)
    #expect(center.downloads.first?.state == .failed)
    #expect(try FileManager.default.contentsOfDirectory(atPath: place.folder.path).isEmpty)
    #expect(toasts.visible.map(\.kind) == [.error])
    let occupied = place.folder.appending(path: "report.pdf")
    try Data("other".utf8).write(to: occupied)
    center.retry(id)
    let again = try #require(center.downloads.first)
    #expect(center.downloads.count == 1)
    await center.wait(again.id)
    #expect(try Data(contentsOf: occupied) == Data("other".utf8))
    #expect(center.downloads.first?.filename == "report 2.pdf")
    #expect(center.downloads.first?.state == .finished)
}

@Test func preCancelledDownloadTransferThrowsWithoutHanging() async throws {
    let place = try scratch()
    defer { discard(place) }
    let staging = place.folder.appending(path: "cancelled.bin")
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        try await DownloadTransfer.fetch(source, staging) { _, _ in }
    }
    let error = await #expect(throws: URLError.self) {
        try await task.value
    }
    #expect(error?.code == .cancelled)
}

private final class Attempts: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}

@MainActor @Test func cancellingStopsTheTransferAndWritesNothing() async throws {
    let place = try scratch()
    defer { discard(place) }
    let toasts = ToastCenter()
    let center = DownloadCenter(defaults: place.defaults, folder: place.folder, toasts: toasts) { _, staging, _ in
        try await Task.sleep(for: .seconds(60))
        try Data().write(to: staging)
    }
    let id = center.save(source, filename: "report.pdf")
    #expect(center.save(source, filename: "report.pdf") == id, "the same file is not fetched twice at once")
    center.cancelAll()
    #expect(center.downloads.first?.state == .cancelled)
    #expect(center.runningCount == 0)
    #expect(try FileManager.default.contentsOfDirectory(atPath: place.folder.path).isEmpty)
    #expect(toasts.visible.isEmpty)
}

private func pasteboard(_ items: [(NSPasteboard.PasteboardType, Data)]) -> NSPasteboard {
    let board = NSPasteboard.withUniqueName()
    board.clearContents()
    let item = NSPasteboardItem()
    for (type, data) in items { item.setData(data, forType: type) }
    board.writeObjects([item])
    return board
}

@Test func pasteAttachesPicturesButLeavesTextToTheField() throws {
    let png = Data([0x89, 0x50, 0x4E, 0x47])
    let boards = [
        pasteboard([(.png, png)]),
        pasteboard([(.png, png), (.string, Data("https://example.com/cat.png".utf8))]),
        pasteboard([(.png, png), (.string, Data("a table cell".utf8))]),
        pasteboard([(.string, Data("hello".utf8))]),
    ]
    defer { boards.forEach { $0.releaseGlobally() } }
    #expect(ComposerPaste.content(of: boards[0]) == .image(png, fileExtension: "png"))
    #expect(ComposerPaste.content(of: boards[1]) == .image(png, fileExtension: "png"))
    #expect(ComposerPaste.content(of: boards[2]) == nil)
    #expect(ComposerPaste.content(of: boards[3]) == nil)

    let file = try ComposerPaste.temporaryFile(png, fileExtension: "png")
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    #expect(file.lastPathComponent == "image.png")
    #expect(try Data(contentsOf: file) == png)
}

@MainActor @Test func downloadCollisionDuringTransferPreservesBothFiles() async throws {
    let place = try scratch()
    defer { discard(place) }
    let folder = place.folder
    let original = folder.appending(path: "report.pdf")
    let center = DownloadCenter(defaults: place.defaults, folder: folder, toasts: ToastCenter(), accountScoped: true) { _, staged, _ in
        try Data("mine".utf8).write(to: original)
        try Data("download".utf8).write(to: staged)
    }
    center.activate(account: 10)
    let id = center.save(source, filename: "report.pdf")
    await center.wait(id)
    let saved = try #require(center.downloads.first)
    #expect(saved.filename == "report 2.pdf")
    #expect(try String(contentsOf: original, encoding: .utf8) == "mine")
    #expect(try String(contentsOf: saved.destination, encoding: .utf8) == "download")
    center.activate(account: 11)
    #expect(center.downloads.isEmpty)
    center.activate(account: 10)
    #expect(center.downloads.first?.destination == saved.destination)
    #expect(center.downloads.first?.source == nil)
    center.activate(account: nil)
    center.forget(account: 10)
    center.activate(account: 10)
    #expect(center.downloads.isEmpty)
    #expect(FileManager.default.fileExists(atPath: saved.destination.path))
}

@Test func downloadNamesWithLongExtensionsStayVisible() {
    let name = DownloadCenter.safeName("x." + String(repeating: "a", count: 210))
    #expect(!name.isEmpty && !name.hasPrefix(".") && name.utf8.count <= 200)
}

@MainActor @Test func saveAsReplacesOnlyTheConfirmedFile() async throws {
    let place = try scratch()
    defer { discard(place) }
    let target = place.folder.appending(path: "chosen.pdf")
    try Data("old".utf8).write(to: target)
    let center = DownloadCenter(defaults: place.defaults, folder: place.folder, toasts: ToastCenter()) { _, staging, _ in
        try Data("new".utf8).write(to: staging)
        try Data("someone else's edit".utf8).write(to: target, options: .atomic)
    }
    await center.wait(center.save(source, to: target))
    #expect(center.downloads.first?.state == .failed)
    #expect(try Data(contentsOf: target) == Data("someone else's edit".utf8))
}

@MainActor @Test func downloadRetryRequiresFreshConsentForSavePanelTargets() async throws {
    let place = try scratch()
    defer { discard(place) }
    let center = DownloadCenter(defaults: place.defaults, folder: place.folder,
                                toasts: ToastCenter(), transfer: writing("retried"))
    let file = place.folder.appending(path: "chosen.pdf")
    let id = center.save(source, to: file)
    center.cancel(id)
    try Data("other".utf8).write(to: file)
    center.retry(id)
    #expect(center.downloads.first?.state == .cancelled)
    let other = place.folder.appending(path: "another.pdf")
    center.retry(id, confirmedDestination: other)
    let retry = try #require(center.downloads.first)
    await center.wait(retry.id)
    #expect(try Data(contentsOf: file) == Data("other".utf8))
    #expect(try Data(contentsOf: other) == Data("retried".utf8))
    center.retry(id, confirmedDestination: file)
    #expect(center.downloads.count == 1)
}

@MainActor @Test func downloadCollisionAfterCancellationKeepsEmojiNameWithinBudget() async throws {
    let place = try scratch()
    defer { discard(place) }
    let center = DownloadCenter(defaults: place.defaults, folder: place.folder,
                                toasts: ToastCenter(), transfer: writing("new"))
    let name = String(repeating: "🌊", count: 60) + ".png"
    let id = center.save(source, filename: name)
    center.cancel(id)
    let first = try #require(center.downloads.first?.destination)
    try Data("existing".utf8).write(to: first)
    center.retry(id)
    let retry = try #require(center.downloads.first)
    await center.wait(retry.id)
    let saved = try #require(center.downloads.first)
    #expect(saved.state == .finished)
    #expect(saved.filename.utf8.count <= 200 && saved.filename.hasSuffix(" 2.png"))
    #expect(try Data(contentsOf: first) == Data("existing".utf8))
    #expect(DownloadCenter.safeName("...") == "attachment")
}

/// Set PANECORD_TEST_DOWNLOAD_DIR to a disposable mounted volume for a
/// cross-volume run. Every run creates and removes only its own subdirectory.
@MainActor @Test func largeSaveStagesOnTheDestinationVolumeAndCancelsBeforePublication() async throws {
    let place = try scratch()
    defer { discard(place) }
    let alternate = ProcessInfo.processInfo.environment["PANECORD_TEST_DOWNLOAD_DIR"]
    let root = alternate.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? place.folder
    let folder = root.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let key = FileAttributeKey.systemNumber
    let volume = try #require(FileManager.default.attributesOfFileSystem(forPath: folder.path)[key] as? NSNumber)
    if alternate != nil {
        let home = try #require(FileManager.default.attributesOfFileSystem(forPath: place.folder.path)[key] as? NSNumber)
        try #require(home != volume)
    }
    let size = 32 * 1024 * 1024
    for cancel in [false, true] {
        let written = AsyncStream<(URL, ContinuousClock.Instant)>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        let destination = folder.appending(path: "save.bin")
        try Data([42]).write(to: destination)
        let center = DownloadCenter(defaults: place.defaults, folder: folder, toasts: ToastCenter()) { _, staging, _ in
            try Data(repeating: 3, count: size).write(to: staging)
            written.continuation.yield((staging, .now))
            written.continuation.finish()
            for await _ in resume.stream { break }
        }
        let id = center.save(source, to: destination)
        let tasks = try #require(Mirror(reflecting: center).descendant("tasks") as? [UUID: Task<Void, Never>])
        let pending = try #require(tasks[id])
        // A filesystem failure before the transfer starts must also unblock the test.
        Task { await pending.value; written.continuation.finish() }
        defer { resume.continuation.finish(); pending.cancel() }
        var events = written.stream.makeAsyncIterator()
        let (staged, _) = try #require(await events.next())
        let actual = try #require(FileManager.default.attributesOfFileSystem(forPath: staged.path)[key] as? NSNumber)
        #expect(volume == actual)
        let start = ContinuousClock.now
        if cancel { center.cancel(id) }
        resume.continuation.finish()
        await pending.value
        let elapsed = start.duration(to: .now)
        #expect(center.downloads.first?.state == (cancel ? .cancelled : .finished))
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        let file = try Data(contentsOf: destination, options: .mappedIfSafe)
        #expect(file.count == (cancel ? 1 : size))
        #expect(file.first == (cancel ? 42 : 3))
        if !cancel {
            let metadata = try destination.resourceValues(forKeys: [.quarantinePropertiesKey])
            #expect(metadata.quarantineProperties != nil)
        }
        FileHandle.standardError.write(Data("DOWNLOAD crossVolume=\(alternate != nil) cancel=\(cancel) size=\(size) elapsed=\(elapsed)\n".utf8))
    }
}
