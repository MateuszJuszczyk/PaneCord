import Testing
@testable import PaneCordKit

struct AccountProfileDraftTests {
    @Test func editingProducesOnlyChangedFieldsIncludingClears() {
        let profile = AccountProfileDetails(bio: "hello", pronouns: "they/them", accentColor: 0x123456,
                                            canEditAccentColor: true, bannerURL: nil)
        var draft = AccountProfileDraft(profile)
        #expect(draft.changes(from: profile) == nil)
        draft.bio = ""
        draft.accentColor = nil
        #expect(draft.changes(from: profile) == AccountProfilePatch(bio: "", pronouns: nil, accentColor: .clear))
        draft.pronouns = ""
        draft.bio = profile.bio
        draft.accentColor = 0
        #expect(draft.changes(from: profile) == AccountProfilePatch(bio: nil, pronouns: "", accentColor: .set(0)))
    }

    @Test func unavailableColorIsOmittedAndInputUsesWireLengths() {
        let profile = AccountProfileDetails(bio: "", pronouns: "", accentColor: nil,
                                            canEditAccentColor: false, bannerURL: nil)
        var draft = AccountProfileDraft(profile)
        draft.accentColor = 0x123456
        #expect(draft.changes(from: profile) == nil)
        #expect(AccountProfileDraft.boundedText("🦀🦀🦀", limit: 2) == "🦀🦀")
        #expect(AccountProfileDraft.boundedText("a\nb", limit: 3) == "ab")
        #expect(AccountProfileDraft.boundedText("a\nb", limit: 3, multiline: true) == "a\nb")
    }
}
