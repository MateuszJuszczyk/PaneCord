import Foundation
import Testing
@testable import PaneCordKit

/// Every language in the picker must ship a complete catalog.
struct ShippedLanguagesTests {
    private func catalog(_ code: String) throws -> [String: String] {
        let bundle = LocalizedString.catalog(for: [code])
        let url = try #require(bundle.resourceURL).appendingPathComponent("Localizable.strings")
        let parsed = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), options: [], format: nil)
        return try #require(parsed as? [String: String])
    }

    @Test(arguments: LocalizedString.supportedLanguages.map(\.code))
    func hasExactlyTheEnglishKeysAndFormatSpecifiers(code: String) throws {
        let english = try LocalizationCatalog.english()
        let translated = try catalog(code)
        if code != "en" { #expect(translated != english, "\(code) resolved to the English catalog") }
        let missing = Set(english.keys).subtracting(translated.keys).sorted()
        let extra = Set(translated.keys).subtracting(english.keys).sorted()
        #expect(missing.isEmpty, "\(code) is missing \(missing.prefix(20))")
        #expect(extra.isEmpty, "\(code) has keys English lacks: \(extra.prefix(20))")
        for (key, value) in translated {
            guard let source = english[key] else { continue }
            #expect(!value.isEmpty || source.isEmpty, "\(code) \(key) is empty")
            #expect(try LocalizationCatalog.formatArguments(in: value) == LocalizationCatalog.formatArguments(in: source), "\(code) \(key): \(value)")
        }
    }

    @Test func chineseAndPortugueseResolveByScriptAndRegion() {
        #expect(LocalizedString.catalogNames(for: "zh-TW") == ["zh-Hant"])
        #expect(LocalizedString.catalogNames(for: "zh-CN") == ["zh-Hans"])
        #expect(LocalizedString.catalogNames(for: "zh-Hans-HK") == ["zh-Hans"])
        #expect(LocalizedString.catalogNames(for: "pt-PT") == ["pt-BR"])
        #expect(LocalizedString.catalogNames(for: "de-AT") == ["de"])
        #expect(LocalizedString.catalogNames(for: "sl-SI") == ["sl"])
    }
}
