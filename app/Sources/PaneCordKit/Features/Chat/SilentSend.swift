import Foundation

/// "Send silently" is Discord's `@silent` prefix. These helpers make it a visible toggle: the
/// prefix is added or removed at the start of the draft and the selection follows the text.
enum SilentSend {
    static let marker = "@silent"

    static func isSilent(_ text: String) -> Bool { MessageDraft.splitSilentPrefix(text).silent }

    /// Adds `@silent ` to the draft, or removes it (and the one space after it) when present.
    /// Selection offsets are UTF-16, as the composer stores them.
    static func toggled(_ text: String, selection: Range<Int>) -> (text: String, selection: Range<Int>) {
        if isSilent(text) {
            var drop = marker.utf16.count
            if let next = text.utf16.dropFirst(drop).first, next == 0x20 || next == 0x0A { drop += 1 }
            let start = String.Index(utf16Offset: drop, in: text)
            return (String(text[start...]), shift(selection, by: -drop, floor: 0))
        }
        let prefix = marker + " "
        return (prefix + text, shift(selection, by: prefix.utf16.count, floor: 0))
    }

    private static func shift(_ range: Range<Int>, by delta: Int, floor: Int) -> Range<Int> {
        max(floor, range.lowerBound + delta)..<max(floor, range.upperBound + delta)
    }
}
