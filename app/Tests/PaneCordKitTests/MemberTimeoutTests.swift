import Foundation
import Testing
@testable import PaneCordKit

@MainActor @Suite struct MemberTimeoutTests {
    private func guildChannel(_ model: AppModel) -> (guild: Snowflake, channel: Snowflake)? {
        for node in model.guildNodes {
            guard case .guild(let guild) = node,
                  let channel = model.channelsByGuild[guild.id]?.first(where: { $0.kind == .text }) else { continue }
            return (guild.id, channel.id)
        }
        return nil
    }

    @Test func optionsStayInsideDiscordsTwentyEightDayCap() {
        #expect(MemberTimeoutOption.all.count == 7)
        #expect(MemberTimeoutOption.all.allSatisfy { $0.seconds <= 2_419_200 })
        #expect(MemberTimeoutOption.all.map(\.seconds) == MemberTimeoutOption.all.map(\.seconds).sorted())
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(MemberTimeoutOption.all[0].deadline(from: now) == now.addingTimeInterval(60))
    }

    @Test func timeoutAppliesAndClearsThroughTheService() async {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        guard let target = guildChannel(model) else { Issue.record("mock account has no guild channel"); return }
        await model.open(channel: target.channel)
        guard let member = model.membersByGuild[target.guild]?.first(where: { $0.id != model.currentUser?.id }) else {
            Issue.record("mock guild has no other member")
            return
        }
        let until = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(await model.timeoutMember(member, until: until))
        #expect(model.memberLoadError == nil)
        #expect(await model.timeoutMember(member, until: nil))
    }

    @Test func selfAndUnknownMembersAreRefused() async {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        guard let target = guildChannel(model) else { Issue.record("mock account has no guild channel"); return }
        await model.open(channel: target.channel)
        guard let own = model.currentUser else { Issue.record("mock account has no user"); return }
        let selfMember = Member(user: own, roles: [])
        #expect(await model.timeoutMember(selfMember, until: Date()) == false)
        let stranger = Member(user: User(id: 0, username: "x", displayName: "X", avatarHue: 0), roles: [])
        #expect(await model.timeoutMember(stranger, until: Date()) == false)
    }

    @Test func isoParsingAcceptsBothDiscordForms() {
        let plain = CoreDiscordClient.isoDate("2026-01-01T00:00:00Z")
        let fractional = CoreDiscordClient.isoDate("2026-01-01T00:00:00.000Z")
        #expect(plain != nil)
        #expect(fractional != nil)
        #expect(plain == fractional)
        #expect(CoreDiscordClient.isoDate("not a date") == nil)
        #expect(CoreDiscordClient.isoDate("") == nil)
    }

    @Test func isoStringRoundTripsThroughTheParser() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let parsed = try #require(CoreDiscordClient.isoDate(CoreDiscordClient.isoString(date)))
        #expect(abs(parsed.timeIntervalSince(date)) < 1)
    }
}
