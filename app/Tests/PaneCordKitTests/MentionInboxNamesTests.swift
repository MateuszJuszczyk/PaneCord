import Testing
@testable import PaneCordKit

@MainActor @Suite struct MentionInboxNamesTests {
    /// The inbox showed the ids of a message's mentions.
    @Test func aPreviewNamesWhoAndWhatIsMentioned() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false, persistsDrafts: false)
        await model.bootstrap()
        let guild = try #require(model.allGuilds.first).id
        await model.select(scope: .guild(guild))
        let me = try #require(model.currentUser), channel = try #require(model.channelsByGuild[guild]?.first)
        let text = model.namingMentions(in: "hi <@\(me.id)> see <#\(channel.id)> <a:party:12> 1 < 2 <@!404>", guild: guild)
        #expect(text.hasPrefix("hi @") && !text.contains(String(me.id)))
        #expect(text.contains("see #\(channel.name) :party: 1 < 2 @unknown-user"))
        #expect(model.namingMentions(in: "plain", guild: nil) == "plain")
    }
}
