import Foundation
import Testing
@testable import PaneCordKit

private func largeUploadUser() -> User { User(id: 1, username: "me", displayName: "Me", avatarHue: 0) }

/// Records the draft it was handed and answers with a message that carries the files.
private actor LargeUploadFixture: DiscordClientService {
    var drafts: [MessageDraft] = []
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        drafts.append(draft)
        return Message(id: 100, channelID: channel, author: largeUploadUser(),
                       content: draft.content, timestamp: Date(),
                       attachments: draft.files.enumerated().map { index, file in
                           Attachment(id: UInt64(index + 1), filename: file.filename,
                                      width: nil, height: nil, placeholderHue: 0, size: file.data.count)
                       },
                       nonce: draft.nonce)
    }
    func currentUser() async throws -> User { largeUploadUser() }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
}

@MainActor
@Suite struct LargeAttachmentTests {
    private func file(_ name: String, bytes: Int) -> MessageUpload {
        MessageUpload(filename: name, data: Data(repeating: 0, count: bytes))
    }

    @Test func aSmallFileTakesTheOneShotPath() {
        let draft = MessageDraft(content: "hi", nonce: "n",
                                 files: [file("a.png", bytes: 1024)])
        #expect(draft.uploadPath == .multipart)
    }

    @Test func aFileOverTheFileCeilingTakesTheStagedPath() {
        let draft = MessageDraft(content: "hi", nonce: "n",
                                 files: [file("a.mov", bytes: MessageDraft.multipartFileLimit + 1)])
        #expect(draft.uploadPath == .staged)
    }

    @Test func aFileExactlyAtTheCeilingStillTakesTheOneShotPath() {
        let draft = MessageDraft(content: "hi", nonce: "n",
                                 files: [file("a.mov", bytes: MessageDraft.multipartFileLimit)])
        #expect(draft.uploadPath == .multipart, "the ceiling itself is allowed")
    }

    @Test func severalSmallFilesThatAddUpTakeTheStagedPath() {
        let each = MessageDraft.multipartFileLimit
        let draft = MessageDraft(content: "hi", nonce: "n",
                                 files: [file("a.bin", bytes: each), file("b.bin", bytes: each)])
        #expect(draft.uploadPath == .staged,
                "two files under the file ceiling can still pass the body ceiling")
    }

    @Test func aDraftWithNoFilesNeedsNeitherPath() {
        let draft = MessageDraft(content: "hi", nonce: "n")
        #expect(draft.uploadPath == .multipart)
        #expect(draft.files.isEmpty)
    }

    @Test func theTimelineAcceptsAFileOverTheOneShotCeiling() async {
        let service = LargeUploadFixture()
        let budget = UploadRetentionBudget(limit: MessageDraft.stagedFileLimit)
        let timeline = ChannelTimeline(channelID: 3, service: service, uploadBudget: budget)
        let big = file("a.mov", bytes: MessageDraft.multipartFileLimit + 1)
        #expect(await timeline.send("caption", author: largeUploadUser(), files: [big]))
        #expect(timeline.lastError == nil)
        let drafts = await service.drafts
        #expect(drafts.count == 1)
        #expect(drafts[0].uploadPath == .staged)
        #expect(drafts[0].files.first?.data.count == MessageDraft.multipartFileLimit + 1)
    }

    @Test func theTimelineStillRejectsAFileNoBudgetCouldHold() async {
        let service = LargeUploadFixture()
        let budget = UploadRetentionBudget(limit: MessageDraft.stagedFileLimit)
        let timeline = ChannelTimeline(channelID: 3, service: service, uploadBudget: budget)
        let tooBig = file("a.mov", bytes: MessageDraft.stagedFileLimit + 1)
        #expect(!(await timeline.send("caption", author: largeUploadUser(), files: [tooBig])))
        #expect(timeline.lastError != nil)
        #expect(await service.drafts.isEmpty)
    }

    @Test func theTimelineStillRejectsMoreThanTenFiles() async {
        let service = LargeUploadFixture()
        let budget = UploadRetentionBudget(limit: MessageDraft.stagedFileLimit)
        let timeline = ChannelTimeline(channelID: 3, service: service, uploadBudget: budget)
        let files = (0..<11).map { file("\($0).png", bytes: 8) }
        #expect(!(await timeline.send("caption", author: largeUploadUser(), files: files)))
        #expect(await service.drafts.isEmpty)
    }

    @Test func theMockRecordsThePathEachSendTook() async throws {
        let service = MockDiscordClient()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let channel = try #require(model.selectedChannelID)
        let timeline = try #require(model.selectedTimeline)
        let me = try #require(model.currentUser)
        #expect(await timeline.send("small", author: me, files: [file("a.png", bytes: 16)]))
        #expect(await timeline.send("large", author: me,
                                    files: [file("b.mov", bytes: MessageDraft.multipartFileLimit + 1)]))
        #expect(await timeline.send("none", author: me))
        let paths = await service.uploadPaths
        #expect(paths == [.multipart, .staged], "a send with no files records nothing")
        #expect(channel != 0)
    }
}
