import SwiftUI

/// Dates and numbers in the interface language. Foundation's own shorthands use the language
/// of the system, which is a different setting.
extension Date {
    func localized(date: FormatStyle.DateStyle, time: FormatStyle.TimeStyle) -> String {
        formatted(FormatStyle(date: date, time: time, locale: LocalizedString.locale))
    }

    /// "yesterday", "2 hours ago".
    func localizedRelative() -> String {
        formatted(RelativeFormatStyle(presentation: .named, locale: LocalizedString.locale))
    }
}

extension Duration {
    /// "5 minutes", with the right plural.
    func localized(in unit: UnitsFormatStyle.Unit) -> String {
        formatted(.units(allowed: [unit], width: .wide).locale(LocalizedString.locale))
    }
}

extension BinaryInteger {
    /// With the separators of the interface language: "12,345".
    var localized: String { formatted(IntegerFormatStyle<Self>(locale: LocalizedString.locale)) }

    /// "5.3 MB".
    var localizedFileSize: String { Int64(self).formatted(.byteCount(style: .file).locale(LocalizedString.locale)) }
}

public extension View {
    /// Rebuilds a window when the interface language changes: texts are resolved while a body
    /// is evaluated. Date pickers read the locale from the environment.
    func interfaceLanguage(_ language: String?) -> some View {
        environment(\.locale, LocalizedString.locale).id(language)
    }
}
