import Foundation
import Testing

@Suite struct HandPointerRuleTests {
    /// A plain button looks like text or a picture, and macOS keeps the arrow over it unless the
    /// view asks for the hand. `.plainHand` does that, a menu has to ask with `.handPointer()`.
    @Test func everyPlainButtonAsksForTheHand() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(files.count > 100)
        for file in files {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() where line.contains(".buttonStyle(.plain)") {
                let next = lines[index..<min(index + 2, lines.count)].joined()
                #expect(next.contains(".handPointer("), "\(file.lastPathComponent):\(index + 1)")
            }
        }
    }
}
