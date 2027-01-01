import Testing
@testable import PaneCordKit

@Suite struct PrivateChannelIconTests {
    @Test func aPrivateChannelIsAnnounced() {
        var channel = Channel(id: 1, guildID: 1, name: "staff", kind: .text, position: 0)
        #expect(!ChannelAnnouncement.text(for: channel).contains(LocalizedString.string("sidebar.channel.private")))
        channel.isPrivate = true
        #expect(ChannelAnnouncement.text(for: channel).contains(LocalizedString.string("sidebar.channel.private")))
    }
}
