import Foundation
import Testing
@testable import PaneCordKit

@Suite struct UnicodeEmojiCatalogueTests {
    @Test func catalogueHasNoDuplicateCharacters() {
        let characters = UnicodeEmoji.allEntries.map(\.character)
        #expect(Set(characters).count == characters.count)
    }

    @Test func catalogueHasNoDuplicateShortcodes() {
        let names = UnicodeEmoji.allEntries.map(\.name)
        #expect(Set(names).count == names.count)
    }

    @Test func everyEntryHasAShortcodeAndKeywords() {
        for entry in UnicodeEmoji.allEntries {
            #expect(!entry.name.isEmpty, "\(entry.character) has no shortcode")
            #expect(!entry.keywords.isEmpty, "\(entry.name) has no keywords")
            #expect(entry.keywords.allSatisfy { !$0.isEmpty }, "\(entry.name) has an empty keyword")
        }
    }

    @Test func everyCharacterIsOneGraphemeCluster() {
        for entry in UnicodeEmoji.allEntries {
            #expect(entry.character.count == 1, "\(entry.name) is \(entry.character.count) grapheme clusters")
        }
    }

    @Test func categoryGroupingIsStable() {
        #expect(UnicodeEmoji.catalogue.map(\.category) == UnicodeEmoji.Category.allCases)
        for section in UnicodeEmoji.catalogue {
            #expect(!section.entries.isEmpty, "\(section.category.title) has no entries")
            #expect(UnicodeEmoji.entries(in: section.category) == section.entries)
        }
        #expect(UnicodeEmoji.allEntries == UnicodeEmoji.catalogue.flatMap(\.entries))
    }

    @Test func everyCategoryHasATitleAndSymbol() {
        for category in UnicodeEmoji.Category.allCases {
            #expect(!category.title.isEmpty)
            #expect(!category.systemImage.isEmpty)
        }
    }

    @Test func searchMatchesShortcodePrefixes() {
        #expect(UnicodeEmoji.search("thumbs").map(\.name) == ["thumbsup"])
        #expect(UnicodeEmoji.search("flag_u").map(\.name) == ["flag_us", "flag_ua"])
    }

    @Test func searchMatchesShortcodeSubstrings() {
        #expect(UnicodeEmoji.search("sweat").map(\.name) == ["sweat_smile", "sweat_drops"])
    }

    @Test func searchMatchesKeywords() {
        #expect(UnicodeEmoji.search("puppy").map(\.name) == ["pleading_face", "dog"])
    }

    @Test func searchIsCaseInsensitive() {
        #expect(UnicodeEmoji.search("THUMBSUP").map(\.name) == UnicodeEmoji.search("thumbsup").map(\.name))
        #expect(UnicodeEmoji.search("Puppy").map(\.name) == ["pleading_face", "dog"])
    }

    @Test func emptyQueryReturnsTheWholeCatalogue() {
        #expect(UnicodeEmoji.search("") == UnicodeEmoji.allEntries)
        #expect(UnicodeEmoji.search("   ") == UnicodeEmoji.allEntries)
    }

    @Test func unmatchedQueryReturnsNothing() {
        #expect(UnicodeEmoji.search("zzzz").isEmpty)
    }

    @Test func searchKeepsCatalogueOrder() {
        let results = UnicodeEmoji.search("heart")
        #expect(!results.isEmpty)
        let positions = results.map { UnicodeEmoji.allEntries.firstIndex(of: $0) ?? -1 }
        #expect(positions == positions.sorted())
    }
}
