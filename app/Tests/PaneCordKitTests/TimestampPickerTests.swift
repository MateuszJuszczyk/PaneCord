import Foundation
import Testing
@testable import PaneCordKit

@Test func timestampTokensUseUnixSecondsAndTheStyleLetter() {
    let date = Date(timeIntervalSince1970: 1_700_000_000.9)
    #expect(DiscordTimestampStyle.shortTime.token(for: date) == "<t:1700000000:t>")
    #expect(DiscordTimestampStyle.relative.token(for: date) == "<t:1700000000:R>")
    #expect(DiscordTimestampStyle.allCases.map(\.rawValue) == ["t", "T", "d", "D", "f", "F", "R"])
}

@Test func timestampPreviewsFollowLocaleAndTimeZone() {
    let date = Date(timeIntervalSince1970: 1_700_000_000) // 2023-11-14 22:13:20 UTC
    let utc = TimeZone(identifier: "UTC")!
    let english = Locale(identifier: "en_US")
    // Newer ICU separates "PM" with a narrow no-break space.
    let time = DiscordTimestampStyle.shortTime.preview(for: date, locale: english, timeZone: utc)
    #expect(time.replacingOccurrences(of: "\u{202F}", with: " ") == "10:13 PM")
    #expect(DiscordTimestampStyle.longDate.preview(for: date, locale: english, timeZone: utc) == "November 14, 2023")
    let warsaw = TimeZone(identifier: "Europe/Warsaw")!
    #expect(DiscordTimestampStyle.shortTime.preview(for: date, locale: Locale(identifier: "pl_PL"), timeZone: warsaw) == "23:13")
    let now = date.addingTimeInterval(-7200)
    #expect(DiscordTimestampStyle.relative.preview(for: date, now: now, locale: english).contains("2 hours"))
}
