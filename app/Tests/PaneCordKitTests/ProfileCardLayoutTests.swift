import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

@MainActor @Suite struct ProfileCardLayoutTests {
    @Test func shortAndLongProfilesFitThePopover() {
        let user = User(id: 1, username: "test", displayName: "Test", avatarHue: 0, status: .unknown)
        func size(bio: String) -> CGSize {
            let profile = UserProfile(user: user, bio: bio, accentColor: 0x2266BB)
            let view = UserProfileView(user: user, developerMode: false, initialProfile: profile)
            return NSHostingView(rootView: view).fittingSize
        }
        let short = size(bio: "Short profile.")
        let long = size(bio: String(repeating: "Long profile text goes here. ", count: 100))
        #expect(short.width == 300 && long.width == 300)
        #expect(short.height > 100 && short.height < 350)
        #expect(long.height > short.height && long.height <= 560)
    }
}
