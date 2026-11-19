import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

@MainActor @Suite struct MemberProjectionTests {
    @Test func unknownPresenceDoesNotCountAsOnline() {
        let member = Member(user: User(id: 1, username: "name", displayName: "Name", avatarHue: 0, status: .unknown), roles: [])
        let sections = MemberListView.sections([member])
        #expect(sections.map(\.title) == ["Presence unknown"])
    }
    @Test func missingUserIsNotInvented() {
        let value = MemberView(userId: 7, user: nil, nick: "Nick", guildAvatarUrl: nil, roleIds: [], timeoutUntil: nil, mute: nil, deaf: nil, flags: nil)
        #expect(CoreDiscordClient.member(value, roles: []) == nil)
    }
    @Test func guildIdentityAndRolesRemainScoped() throws {
        let user = AccountUser(id: 7, username: "name", displayName: "Global", bot: false,
                               avatarUrl: "https://cdn.discordapp.com/avatars/7/a.webp", status: "idle", activities: ["Activity"], activityViews: [], avatarDecoration: nil, nameplate: nil, nameStyle: nil)
        let value = MemberView(userId: 7, user: user, nick: "Guild nick",
                               guildAvatarUrl: "https://cdn.discordapp.com/guilds/1/users/7/avatars/b.webp", roleIds: [9], timeoutUntil: nil,
                               mute: nil, deaf: nil, flags: nil)
        let roles = [MemberRole(id: 9, name: "Member", color: 0x123456, position: 2,
                                hoist: nil, mentionable: nil, managed: nil),
                     MemberRole(id: 10, name: "Other", color: 0xff0000, position: 3,
                                hoist: nil, mentionable: nil, managed: nil)]
        let member = try #require(CoreDiscordClient.member(value, roles: roles))
        #expect(member.displayName == "Guild nick")
        #expect(member.user.avatarURL?.path.contains("/guilds/1/") == true)
        #expect(member.user.status == .idle)
        #expect(member.user.activities == ["Activity"])
        #expect(member.roles.map(\.id) == [9])
        #expect(member.colorRole?.color == 0x123456)
        #expect(member.hoistRole == nil)
    }
}
