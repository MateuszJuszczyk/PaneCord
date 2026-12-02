import Foundation

/// The palette snapshot used at launch. No remote package or URL is needed to render it.
struct CommunityTheme: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let light: ThemePalette?
    let dark: ThemePalette?
}

struct ThemePalette: Codable, Equatable, Sendable {
    let base: UInt32?
    let sidebar: UInt32?
    let chat: UInt32?
    let raised: UInt32?
    let accent: UInt32?

    init(colors: [String: String]) {
        base = Self.rgb(colors["base"])
        sidebar = Self.rgb(colors["sidebar"])
        chat = Self.rgb(colors["chat"])
        raised = Self.rgb(colors["raised"])
        accent = Self.rgb(colors["accent"])
    }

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
