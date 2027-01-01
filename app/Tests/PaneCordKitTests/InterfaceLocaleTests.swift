import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

@MainActor
@Suite("Dates in the interface language")
struct InterfaceLocaleTests {
    private let system = Locale(identifier: "en_US@rg=gbzzzz")
    private let noon = Date(timeIntervalSince1970: 1_798_027_200) // Wednesday, 23 December 2026, 12:00 UTC

    private func scratch() -> UserDefaults {
        let name = "PaneCordTests.locale.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func weekday(_ locale: Locale) -> String {
        var style = Date.FormatStyle(locale: locale).weekday(.wide)
        style.timeZone = .gmt
        return noon.formatted(style)
    }

    @Test func namesComeFromTheChosenLanguage() {
        #expect(weekday(LocalizedString.locale(for: "de", system: system)) == "Mittwoch")
        #expect(weekday(LocalizedString.locale(for: "pl", system: system)) == "środa")
        #expect(weekday(LocalizedString.locale(for: "zh-Hant", system: system)) == "星期三")
        // An English interface on a Polish Mac reads in English throughout.
        #expect(weekday(LocalizedString.locale(for: "en", system: Locale(identifier: "pl_PL"))) == "Wednesday")
    }

    @Test func regionAndClockStayThoseOfTheSystem() {
        let german = LocalizedString.locale(for: "de", system: system)
        #expect(german.region?.identifier == "GB")
        #expect(german.firstDayOfWeek == system.firstDayOfWeek)
        #expect(LocalizedString.locale(for: "de", system: Locale(identifier: "de_DE@hours=h12")).hourCycle == .oneToTwelve)
        #expect(LocalizedString.locale(for: "de", system: Locale(identifier: "en_GB@hours=h12")).hourCycle == .oneToTwelve)
    }

    @Test func theSystemLocaleIsKeptWhenTheLanguageIsTheSame() {
        #expect(LocalizedString.locale(for: "en", system: system) == system)
    }

    @Test func macOSIsToldTheLanguageOnlyWhenOneIsChosen() {
        let defaults = scratch()
        let store = LocalizationStore(defaults: defaults)
        store.setLanguage("de", defaults: defaults)
        #expect(defaults.stringArray(forKey: LocalizationStore.systemLanguagesKey) == ["de"])
        store.setLanguage(nil, defaults: defaults)
        #expect(defaults.stringArray(forKey: LocalizationStore.systemLanguagesKey) != ["de"])
        // A choice made in System Settings is not PaneCord's to remove.
        defaults.set(["pl"], forKey: LocalizationStore.systemLanguagesKey)
        store.nameSystemMenus(defaults: defaults)
        #expect(defaults.stringArray(forKey: LocalizationStore.systemLanguagesKey) == ["pl"])
    }

    /// Without a German or Polish catalog the texts would be English, and so must be the dates.
    @Test func followingTheSystemUsesTheLanguageOfTheTexts() {
        #expect(LocalizedString.followedLanguage(["de-AT", "en"]) == "de-AT")
        #expect(LocalizedString.followedLanguage(["nl-NL", "pl-PL"]) == "pl-PL")
        #expect(LocalizedString.followedLanguage(["nl-NL"]) == "en")
    }

    /// The list saves heights together with the context and compares the two contexts later.
    @Test func aSavedHeightBelongsToTheLanguageItWasMeasuredIn() {
        let current = RowContext(density: .cozy, accent: .monochrome, meID: 1, roleColors: [:], displayNames: [:])
        var saved = current
        saved.language = "xx"
        #expect(current.language == LocalizedString.override)
        #expect(saved.layoutKey != current.layoutKey)
    }

    @Test func datePickersFollowTheInterface() throws {
        func find(_ view: NSView) -> NSDatePicker? { (view as? NSDatePicker) ?? view.subviews.lazy.compactMap(find).first }
        let host = NSHostingView(rootView: DatePicker("", selection: .constant(noon)).interfaceLanguage("en"))
        host.frame = NSRect(x: 0, y: 0, width: 300, height: 60)
        host.layoutSubtreeIfNeeded()
        #expect(try #require(find(host)).locale?.identifier == LocalizedString.locale.identifier)
    }
}
