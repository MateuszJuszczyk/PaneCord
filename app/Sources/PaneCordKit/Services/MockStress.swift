import Foundation

/// DEBUG and explicit mock opt-in are both required. No session, credential or transport dependency.
public enum MockStress {
    public static func allows(mock: Bool, requested: Bool) -> Bool {
        #if DEBUG
        mock && requested
        #else
        false
        #endif
    }
    public static var enabled: Bool {
        allows(mock: UserDefaults.standard.bool(forKey: "PaneCordMock") || ProcessInfo.processInfo.environment["PANECORD_MOCK"] == "1",
               requested: UserDefaults.standard.bool(forKey: "PaneCordMockStress"))
    }
    #if DEBUG
    public static let channelID: Snowflake = 999_000
    public static func messages() -> [Message] {
        let author = User(id: 999_001, username: "synthetic", displayName: "Synthetic", avatarHue: 0)
        return (0..<10_000).map { index in
            Message(id: UInt64(index + 1), channelID: channelID, author: author,
                    content: "Synthetic message \(index)", timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double(index)))
        }
    }
    /// Each batch changes 100 distinct rows; cycles repeat IDs with increasing counts.
    public static func reactions(batch: Int) -> [Message] {
        precondition(batch >= 0 && batch < 1_000_000)
        let all = messages()
        return (0..<100).map { offset in
            var message = all[(batch % 100) * 100 + offset]
            message.reactions = [Reaction(emoji: "👍", count: batch / 100 + 1, me: false)]
            return message
        }
    }
    #endif
}
