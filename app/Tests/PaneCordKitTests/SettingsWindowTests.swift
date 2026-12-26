import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

@MainActor private final class ContentLog { var visibilities: [ObjectIdentifier: SettingsWindow.Visibility] = [:] }

private struct Probe: View {
    let log: ContentLog
    @Environment(SettingsWindow.Visibility.self) private var visibility
    var body: some View {
        log.visibilities[ObjectIdentifier(visibility)] = visibility
        return Text("Settings").frame(width: 300, height: 200)
    }
}

@Test @MainActor func preparedSettingsStayOffScreenUntilOpened() async throws {
    let settings = SettingsWindow()
    #expect(!settings.show(), "Nothing to show before the content is known")
    let log = ContentLog()
    settings.configure { Probe(log: log) }
    settings.prepare()
    // Built, but not open: panes use this to hold back their server requests.
    let prepared = try #require(log.visibilities.values.first)
    #expect(!prepared.isVisible)
    let window = try #require(NSApplication.shared.windows.first { $0.delegate === settings })
    #expect(window.alphaValue == 0)
    for _ in 0..<100 where window.isVisible { try await Task.sleep(for: .milliseconds(20)) }
    #expect(!window.isVisible)

    #expect(settings.show())
    #expect(window.alphaValue == 1)
    #expect(window.isVisible)
    #expect(prepared.isVisible)

    let commandW = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                                 windowNumber: window.windowNumber, context: nil, characters: "w",
                                                 charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13))
    #expect(window.performKeyEquivalent(with: commandW))
    #expect(!window.isVisible)
    #expect(!prepared.isVisible)
    // The next opening gets fresh content, which tears the previous pane down.
    for _ in 0..<50 where log.visibilities.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
    #expect(log.visibilities.count == 2)
    #expect(log.visibilities.values.allSatisfy { !$0.isVisible })
}
