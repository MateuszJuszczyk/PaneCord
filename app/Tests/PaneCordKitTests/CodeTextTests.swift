import Foundation
import Security
import Testing
@testable import PaneCordKit

/// Texts that used to be written in the code, so they were English in every language.
@Suite struct CodeTextTests {
    private func user(_ activities: [String], _ rich: [RichActivity]) -> User {
        User(id: 1, username: "a", displayName: "A", avatarHue: 0, activities: activities, richActivities: rich)
    }

    /// The core writes "Listening to Spotify". Only a line that belongs to an activity is worded again.
    @Test func anActivityLineComesFromTheCatalog() {
        let spotify = RichActivity(kind: 2, name: "Spotify")
        #expect(spotify.line == LocalizedString.string("activity.line.listening", "Spotify"))
        #expect(user(["Listening to Spotify"], [spotify]).activityLine == spotify.line)
        #expect(LocalizedString.string("activity.line.listening", language: "de") == "Hört %@")
    }

    @Test func aCustomStatusIsNeverReworded() {
        let status = RichActivity(kind: RichActivity.customStatusKind, state: "Playing hard to get")
        #expect(status.line == "Playing hard to get")
        #expect(user(["Playing hard to get"], [status]).activityLine == "Playing hard to get")
        #expect(user(["Playing hard to get"], []).activityLine == "Playing hard to get")
        #expect(user([], []).activityLine == nil)
    }

    @Test(arguments: [ChannelKind.category, .text, .announcement, .forum, .media, .voice, .stage])
    func everyChannelKindIsSpoken(kind: ChannelKind) {
        let key = "sidebar.channel.spoken.\(kind.rawValue)"
        #expect(LocalizedString.string(key) != key)
    }

    /// This one was Polish for everybody.
    @Test func aKeychainFailureIsShownInTheInterfaceLanguage() {
        let text = KeychainFailure(status: errSecAuthFailed).localizedDescription
        #expect(text == LocalizedString.string("login.failure.keychain", Int64(errSecAuthFailed)))
        #expect(SignInFailureMessage.safeText(text) == text)
    }
}
