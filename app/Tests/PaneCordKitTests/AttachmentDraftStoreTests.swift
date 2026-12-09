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

@Test @MainActor func attachmentDraftRejectsStaleCompletion() async {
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

@Test @MainActor func attachmentDraftClearAndRemovalInvalidateHeldLoads() async {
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
