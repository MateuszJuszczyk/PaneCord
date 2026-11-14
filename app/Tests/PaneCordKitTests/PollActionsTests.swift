import Foundation
import Testing
@testable import PaneCordKit

@Test func mockPollCreationVotingWithdrawalAndEnd() async throws {
    let client = MockDiscordClient(messagesPerChannel: 2)
    let guild = try #require(try await client.guilds().first?.allGuilds.first)
    let channel = try #require(try await client.channels(guild: guild.id).first(where: { $0.kind.isMessageable }))
    try await client.createPoll(channel: channel.id, draft: PollDraft(question: "Choose", answers: ["One", "Two"], duration: 24, multiselect: true))
    let created = try #require(try await client.messages(channel: channel.id, before: nil, limit: 1).last)
    try await client.votePoll(channel: channel.id, message: created.id, answers: [1, 2])
    var updated = try #require(try await client.messagesAround(channel: channel.id, message: created.id, limit: 1).first?.poll)
    #expect(updated.count(for: updated.answers[0])?.meVoted == true)
    #expect(updated.count(for: updated.answers[1])?.count == 1)
    try await client.votePoll(channel: channel.id, message: created.id, answers: [])
    updated = try #require(try await client.messagesAround(channel: channel.id, message: created.id, limit: 1).first?.poll)
    #expect(updated.count(for: updated.answers[0])?.count == 0)
    #expect(updated.count(for: updated.answers[0])?.meVoted == false)
    try await client.endPoll(channel: channel.id, message: created.id)
    updated = try #require(try await client.messagesAround(channel: channel.id, message: created.id, limit: 1).first?.poll)
    #expect(updated.results?.isFinalized == true)
}
