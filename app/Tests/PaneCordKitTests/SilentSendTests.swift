import Testing
@testable import PaneCordKit

struct SilentSendTests {
    @Test func addingPrefixesTheMarkerAndShiftsTheSelection() {
        let result = SilentSend.toggled("hello", selection: 2..<4)
        #expect(result.text == "@silent hello")
        #expect(result.selection == 10..<12)
        #expect(SilentSend.isSilent(result.text))
        #expect(MessageDraft.splitSilentPrefix(result.text).content == "hello")
    }

    @Test func removingDropsTheMarkerAndOneSpace() {
        let result = SilentSend.toggled("@silent hello", selection: 10..<12)
        #expect(result.text == "hello")
        #expect(result.selection == 2..<4)
        #expect(SilentSend.toggled("@silent", selection: 7..<7).text == "")
        #expect(SilentSend.toggled("@silent\nhi", selection: 0..<0).text == "hi")
    }

    @Test func selectionInsideTheMarkerClampsToTheStart() {
        #expect(SilentSend.toggled("@silent hi", selection: 3..<5).selection == 0..<0)
    }

    @Test func togglingTwiceRestoresTheDraft() {
        for text in ["", "hi there", "multi\nline", "日本語"] {
            let once = SilentSend.toggled(text, selection: 0..<0)
            #expect(SilentSend.toggled(once.text, selection: once.selection).text == text)
        }
    }

    @Test func similarWordsAreNotTheMarker() {
        #expect(!SilentSend.isSilent("@silentfoo"))
        #expect(!SilentSend.isSilent("hi @silent"))
        #expect(SilentSend.toggled("@silentfoo", selection: 0..<0).text == "@silent @silentfoo")
    }
}
