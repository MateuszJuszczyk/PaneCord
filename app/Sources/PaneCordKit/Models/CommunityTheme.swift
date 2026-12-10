import Foundation

/// The palette snapshot used at launch. No remote package or URL is needed to render it.
struct CommunityTheme: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let light: ThemePalette?
    let dark: ThemePalette?
    /// Theme `style` metrics; absent keeps the built-in ones.
    var bodySize: Double?
    var radius: Double?
}

struct ThemePalette: Codable, Equatable, Sendable {
    var base: UInt32?
    var sidebar: UInt32?
    var chat: UInt32?
    var raised: UInt32?
    var accent: UInt32?
    var text: UInt32?
    var muted: UInt32?

    init(colors: [String: String]) {
        base = Self.rgb(colors["base"])
        sidebar = Self.rgb(colors["sidebar"])
        chat = Self.rgb(colors["chat"])
        raised = Self.rgb(colors["raised"])
        accent = Self.rgb(colors["accent"])
        text = Self.rgb(colors["text"])
        muted = Self.rgb(colors["muted"])
    }

    /// The colour tokens as a theme package writes them.
    var colors: [String: String] {
        let pairs = [("base", base), ("sidebar", sidebar), ("chat", chat), ("raised", raised),
                     ("accent", accent), ("text", text), ("muted", muted)]
        return Dictionary(uniqueKeysWithValues: pairs.compactMap { name, value in
            value.map { (name, String(format: "#%06X", $0 & 0xFF_FF_FF)) }
        })
    }

    var isEmpty: Bool { colors.isEmpty }

    private static func rgb(_ hex: String?) -> UInt32? {
        guard let hex, hex.hasPrefix("#") else { return nil }
        let digits = hex.dropFirst()
        guard digits.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
            return nil
        }
        switch digits.utf8.count {
        case 6: return UInt32(digits, radix: 16)
        case 8 where digits.suffix(2).uppercased() == "FF": return UInt32(digits.prefix(6), radix: 16)
        default: return nil
        }
    }
}
