import Foundation

public struct PollDraft: Sendable {
    public var question: String
    public var answers: [String]
    public var duration: UInt32
    public var multiselect: Bool
    public init(question: String, answers: [String], duration: UInt32, multiselect: Bool) {
        self.question = question; self.answers = answers; self.duration = duration; self.multiselect = multiselect
    }
}
public protocol PollClientService: Sendable {
    func createPoll(channel: Snowflake, draft: PollDraft) async throws
    func votePoll(channel: Snowflake, message: Snowflake, answers: [UInt64]) async throws
    func endPoll(channel: Snowflake, message: Snowflake) async throws
}
