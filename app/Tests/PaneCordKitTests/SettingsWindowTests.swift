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

/// The content fills the whole window, so it must lie under the window's own buttons.
@Test @MainActor func theCloseButtonOfSettingsIsNotCoveredByTheContent() async throws {
    let settings = SettingsWindow()
    settings.configure { Color.black.frame(width: 300, height: 200).ignoresSafeArea() }
    // A prepared window is fully transparent, so nobody sees this one.
    settings.prepare()
    let window = try #require(NSApplication.shared.windows.first { $0.delegate === settings })
    defer { window.orderOut(nil) }
    let frame = try #require(window.contentView?.superview), button = try #require(window.standardWindowButton(.closeButton))
    for _ in 0..<100 where window.frame.width < 300 { frame.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(5)) }
    #expect(window.alphaValue == 0)
    let center = frame.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), from: button)
    #expect(frame.hitTest(center) === button)
}

/// SwiftUI makes the other windows and their content first. The material then changes the style.
/// Reduce Transparency has no material, so there the window keeps its own title bar.
@Test(arguments: [false, true]) @MainActor func otherTranslucentWindowsKeepTheirButtons(reduced: Bool) async throws {
    let suite = "PaneCordTests.translucentWindow.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 420, height: 300),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.contentViewController = NSHostingController(rootView: DownloadsView()
        .defaultAppStorage(defaults)
        .environment(\._accessibilityReduceTransparency, reduced))
    window.orderBack(nil)
    defer { window.orderOut(nil); window.contentViewController = nil }
    for _ in 0..<100 where reduced || !window.styleMask.contains(.fullSizeContentView) {
        window.layoutIfNeeded(); try await Task.sleep(for: .milliseconds(5))
    }
    #expect(window.styleMask.contains(.fullSizeContentView) != reduced)
    let frame = try #require(window.contentView?.superview), button = try #require(window.standardWindowButton(.closeButton))
    frame.layoutSubtreeIfNeeded()
    let center = frame.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), from: button)
    #expect(frame.hitTest(center) === button)
}

/// Windows without an account read what was saved last, and start with the standard look.
@Test func aSavedAppearanceIsReadBackAndRubbishIsNot() throws {
    var saved = AppearanceSettings()
    saved.transparency = 0.25
    #expect(AppearanceSettings(saved: try JSONEncoder().encode(saved)) == saved)
    #expect(AppearanceSettings(saved: Data()) == AppearanceSettings())
    #expect(AppearanceSettings(saved: Data("no".utf8)) == AppearanceSettings())
}
