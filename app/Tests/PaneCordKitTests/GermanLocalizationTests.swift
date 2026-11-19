import Foundation
import Testing
@testable import PaneCordKit

/// The German catalog has to cover the English one key for key, keep every format specifier
/// and reach the resource bundle, or the app silently falls back to English.
struct GermanLocalizationTests {
    private static let catalog = LocalizationCatalog.german

    @Test func catalogsCoverTheSameKeys() throws {
        try Self.catalog.expectSameKeysAsEnglish()
    }

    @Test func everyGermanValueIsTranslated() throws {
        try Self.catalog.expectEveryValueTranslated()
    }

    @Test func germanValuesKeepEveryFormatSpecifier() throws {
        try Self.catalog.expectFormatSpecifiersPreserved()
    }

    @Test func germanCatalogIsBundledAndSelected() throws {
        try Self.catalog.expectBundledAndSelected()
    }
}
