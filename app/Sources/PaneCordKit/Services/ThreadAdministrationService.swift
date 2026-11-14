import Foundation
import PaneCordCore

public protocol ThreadAdministrationService: Sendable {
    func createStandaloneThread(parent: Channel, name: String, privateThread: Bool, invitable: Bool) async throws -> Channel
    func setThreadLocked(_ thread: Channel, locked: Bool) async throws
}
extension CoreDiscordClient: ThreadAdministrationService {
    public func createStandaloneThread(parent: Channel, name: String, privateThread: Bool, invitable: Bool) async throws -> Channel {
        guard parent.kind == .text, parent.threadKind == nil else { throw DiscordServiceError.unknownChannel }
        let c = try await client.createStandaloneThread(guild: parent.guildID, parent: parent.id, name: name, private: privateThread, invitable: invitable)
        return Channel(id: c.id, guildID: parent.guildID, name: c.name, kind: .text, parentID: parent.id, position: Int(c.position), threadKind: ThreadChannelKind(rawValue: UInt32(c.kind)), threadArchived: c.threadArchived)
    }
    public func setThreadLocked(_ thread: Channel, locked: Bool) async throws {
        guard let parent = thread.parentID, thread.threadKind != nil else { throw DiscordServiceError.unknownChannel }
        try await client.setThreadLocked(guild: thread.guildID, parent: parent, thread: thread.id, locked: locked)
    }
}
