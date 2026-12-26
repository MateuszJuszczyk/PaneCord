import Foundation
import Testing
@testable import PaneCordKit

private func row(_ id: Snowflake, _ text: String = "original") -> Message {
    Message(id: id, channelID: 3, author: User(id: 1, username: "fixture", displayName: "Fixture", avatarHue: 0),
            content: text, timestamp: Date(timeIntervalSince1970: Double(id)))
}

private actor ReturnService: DiscordClientService {
    private var resume: CheckedContinuation<Void, Never>?
    private var entered: CheckedContinuation<Void, Never>?

    private func pause() async {
        await withCheckedContinuation {
            resume = $0
            entered?.resume()
            entered = nil
        }
    }

    func waitForRequest() async {
        if resume == nil { await withCheckedContinuation { entered = $0 } }
    }

    func finish() {
        resume?.resume()
        resume = nil
    }

    func messagesAround(channel: Snowflake, message: Snowflake, limit: Int) async throws -> [Message] {
        [row(10)]
    }

    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        await pause()
        return [row(98), row(99), row(100)]
    }

    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        await pause()
        return row(101)
    }

    func sendSticker(channel: Snowflake, sticker: Snowflake, nonce: String) async throws -> Message {
        await pause()
        return row(101)
    }

    func currentUser() async throws -> User { row(1).author }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
}

@Suite @MainActor struct ChannelTimelineReturnTests {
    @Test func returnPreservesLiveChanges() async {
        let service = ReturnService()
        let timeline = ChannelTimeline(channelID: 3, service: service)
        await timeline.open(target: 10, focusTable: true)
        let request = Task { await timeline.returnToLatest() }
        await service.waitForRequest()
        timeline.apply([.upsert(row(101)), .upsert(row(100, "edited")), .remove(99), .upsert(row(102)), .remove(102)])
        await service.finish()
        await request.value
        #expect(timeline.messages.map(\.id) == [98, 100, 101])
        #expect(timeline.messages.first { $0.id == 100 }?.content == "edited")
    }

    @Test(arguments: [false, true])
    func firstSendKeepsOrder(sticker: Bool) async {
        let service = ReturnService()
        let timeline = ChannelTimeline(channelID: 3, service: service)
        let request = Task {
            if sticker {
                return await timeline.sendSticker(Sticker(id: 5, name: "test", format: .png, url: nil), author: row(1).author)
            }
            return await timeline.send("first", author: row(1).author)
        }
        await service.waitForRequest()
        timeline.receive(row(102))
        await service.finish()
        #expect(await request.value)
        #expect(timeline.messages.map(\.id) == [101, 102])
    }
}
