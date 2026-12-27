import Foundation
import SwiftUI
import Testing
@testable import PaneCordKit

@MainActor
struct ThemeAndFontTests {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "ThemeAndFontTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func themePackagesRoundTripColoursAndStyle() throws {
        var draft = ThemeDraft(theme: nil, fallbackName: "Sea Glass!")
        draft.dark.chat = 0x15252A
        draft.dark.text = 0xEEEEEE
        draft.light.accent = 0x087F8C
        draft.radius = 4
        draft.bodySize = 16
        let theme = draft.theme
        #expect(theme.id == "custom-sea-glass")
        let decoded = try ThemePackage.decode(ThemePackage.encode(theme))
        #expect(decoded == theme)
        #expect(ThemeDraft(theme: decoded, fallbackName: "") == draft)
    }

    @Test func importedPackagesReadAndNonThemesAreRefused() throws {
        let imported = ##"{"manifest":{"api_version":1,"id":"forest","name":"Forest","version":"2","author":"a","license":"MIT","source":"x","kind":"theme"},"theme":{"dark":{"colors":{"chat":"#102010","hover":"#112211","accent":"#55CBD7FF"}},"style":{"widget_radius":2,"icon_size":20}},"background_image":[1,2,3]}"##
        let theme = try ThemePackage.decode(Data(imported.utf8))
        #expect(theme.dark?.chat == 0x102010 && theme.dark?.accent == 0x55CBD7)
        #expect(theme.radius == 2 && theme.bodySize == nil && theme.light == nil)
        for refused in ["{}", "not json",
                        #"{"manifest":{"api_version":1,"id":"p","name":"P","kind":"plugin"},"theme":{}}"#,
                        #"{"manifest":{"api_version":1,"id":"p","name":"P","kind":"theme"},"theme":{}}"#] {
            #expect(throws: ThemePackage.Failure.notATheme) { try ThemePackage.decode(Data(refused.utf8)) }
        }
    }

    @Test func themeMetricsScaleTextAndCorners() {
        let typography = Typography()
        typography.apply(theme: CommunityTheme(id: "a", name: "A", light: nil, dark: nil, bodySize: 18, radius: 4))
        #expect(typography.style.scale == 1.2)
        #expect(typography.style.cornerRadius(10) == 5)
        typography.apply(theme: nil)
        #expect(typography.style == TypographyStyle())
        #expect(RowLayoutKey(density: .cozy) != RowLayoutKey(density: .cozy, type: TypographyStyle(textFont: "Menlo")))
    }

    @Test func illegibleThemeColoursAreReportedAsIgnored() {
        #expect(ThemeEditorSheet.applies(0xFFFFFF, token: "text", dark: true))
        #expect(!ThemeEditorSheet.applies(0x222222, token: "text", dark: true))
        #expect(!ThemeEditorSheet.applies(0xFFFFFF, token: "chat", dark: true))
        #expect(ThemeEditorSheet.applies(0x101010, token: "chat", dark: true))
    }

    @Test func importedFontsPersistAndResetAndBadFilesAreRefused() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = try #require(UserDefaults(suiteName: "ThemeAndFontTests.\(UUID().uuidString)"))
        let typography = Typography()
        let library = FontLibrary(directory: directory.appending(path: "Fonts"), defaults: defaults,
                                  typography: typography)

        let broken = directory.appending(path: "broken.ttf")
        try Data("not a font".utf8).write(to: broken)
        #expect(throws: FontLibrary.Failure.unreadable) { try library.importFont(from: broken, for: .code) }
        #expect(throws: FontLibrary.Failure.unsupported) {
            try library.importFont(from: directory.appending(path: "a.woff"), for: .code)
        }
        #expect(typography.style.codeFont == nil)

        let source = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Courier New.ttf")
        try library.importFont(from: source, for: .code)
        let name = try #require(library.faces[.code]?.postScriptName)
        #expect(typography.style.codeFont == name)

        let restored = Typography()
        _ = FontLibrary(directory: directory.appending(path: "Fonts"), defaults: defaults, typography: restored)
        #expect(restored.style.codeFont == name)

        library.remove(.code)
        #expect(typography.style.codeFont == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.appending(path: "Fonts").path).isEmpty)
    }

    @Test func installedFontsAreListedPersistAndReplaceImports() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let folder = directory.appending(path: "Fonts")
        let defaults = try #require(UserDefaults(suiteName: "ThemeAndFontTests.\(UUID().uuidString)"))
        let typography = Typography()
        let library = FontLibrary(directory: folder, defaults: defaults, typography: typography)
        #expect(library.installedFamilies().contains("Menlo"))
        #expect(!library.installedFamilies().contains { $0.hasPrefix(".") })

        try library.importFont(from: URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Courier New.ttf"), for: .code)
        try library.selectInstalled(family: "Menlo", for: .code)
        #expect(typography.style.codeFont == "Menlo-Regular")
        #expect(library.faces[.code]?.file == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)

        #expect(throws: FontLibrary.Failure.unreadable) {
            try library.selectInstalled(family: "No Such Family", for: .code)
        }
        #expect(typography.style.codeFont == "Menlo-Regular")

        let restored = Typography()
        _ = FontLibrary(directory: folder, defaults: defaults, typography: restored)
        #expect(restored.style.codeFont == "Menlo-Regular")

        library.remove(.code)
        #expect(typography.style.codeFont == nil)
    }
}

@MainActor
struct RecordableActionTests {
    @Test func actionsStartUnassignedRecordLikeNavigationAndResetToUnassigned() throws {
        let defaults = try #require(UserDefaults(suiteName: "RecordableActionTests.\(UUID().uuidString)"))
        let shortcuts = NavigationShortcuts(defaults: defaults)
        #expect(!shortcuts[.toggleMute].isAssigned && !shortcuts[.threads].isAssigned)
        #expect(shortcuts.menuShortcuts[.toggleMute] == nil)

        let chord = NavigationChord("j", modifiers: [.command, .control])
        try shortcuts.assign(chord, to: .toggleMute)
        #expect(shortcuts.menuShortcuts[.toggleMute] != nil)
        #expect(throws: NavigationShortcutError.duplicate(.toggleMute)) {
            try shortcuts.assign(chord, to: .toggleDeafen)
        }
        #expect(NavigationShortcuts(defaults: defaults)[.toggleMute] == chord)

        try shortcuts.assign(NavigationCommand.toggleMute.defaultChord, to: .toggleMute)
        #expect(!shortcuts[.toggleMute].isAssigned && !shortcuts.hasOverrides)
    }
}
