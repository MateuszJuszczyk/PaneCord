import Foundation
import Testing
@testable import PaneCordKit

@Suite struct MediaCachePermissionTests {
    private static func regularFiles(under root: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var files: [URL] = []
        for case let item as URL in enumerator {
            if (try? item.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { files.append(item) }
        }
        return files
    }

    private func mode(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return ((attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1) & 0o777
    }

    @Test func diskCacheFilesAndDirectoryAreOwnerOnly() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = URL(string: "https://cdn.discordapp.com/attachments/111/222/synthetic.png")!
        let pipeline = MediaPipeline(cacheRoot: root, downloader: { _, _ in Data([7]) })
        pipeline.beginAccount()
        #expect(await pipeline.originalData(for: url) == Data([7]))
        await pipeline.waitForDiskOperations()

        // Enumerate before endAccount(), which purges the session cache.
        let files = Self.regularFiles(under: root)
        let cacheDirectories = Set(files.map { $0.deletingLastPathComponent() })
        #expect(!files.isEmpty)
        for file in files { #expect(try mode(of: file) == 0o600, "file \(file.lastPathComponent)") }
        for directory in cacheDirectories { #expect(try mode(of: directory) == 0o700, "directory \(directory.path)") }
        pipeline.endAccount()
    }

    @Test func writtenAndExistingStagedFilesAreTightened() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        let existing = root.appendingPathComponent("staged.bin")
        try Data([1]).write(to: existing)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: existing.path)

        try PrivateCacheFile.write(Data([2]), to: root.appendingPathComponent("new.bin"), options: [])
        PrivateCacheFile.tightenContents(of: root)

        #expect(try mode(of: root) == 0o700)
        #expect(try mode(of: existing) == 0o600)
        #expect(try mode(of: root.appendingPathComponent("new.bin")) == 0o600)
    }
}
