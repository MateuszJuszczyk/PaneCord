import Foundation

/// Resolves catalog keys against the PaneCordKit resource bundle. SwiftUI's
/// `LocalizedStringKey` overloads look in the main bundle, which does not carry
/// this target's catalog, so every user-facing string goes through here instead.
enum LocalizedString {
    static let bundle = Bundle.module

    static func string(_ key: String) -> String {
        NSLocalizedString(key, bundle: bundle, comment: "")
    }

    /// For values assembled at runtime, such as a counter or a version line.
    static func string(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: string(key), arguments: arguments)
    }
}
