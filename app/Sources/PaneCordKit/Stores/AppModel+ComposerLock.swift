import Foundation

/// Why the account cannot write in a channel.
public enum ComposerLock: Equatable, Sendable {
    case noPermission
    /// Only those who manage threads can go on in a locked one.
    case lockedThread

    var message: String {
        switch self {
        case .noPermission: LocalizedString.string("chat.composer.lockedPermission")
        case .lockedThread: LocalizedString.string("chat.composer.lockedThread")
        }
    }
}

extension AppModel {
    /// Reads whether the account may write here. Only a certain no locks: while the server's roles
    /// or the own membership are still missing, the answer is unknown and the composer stays.
    func refreshComposerLock(_ id: Snowflake) async {
        let channel = guild(owningChannel: id).flatMap { channelsByGuild[$0]?.first { $0.id == id } } ?? threads[id]
        var lock: ComposerLock?
        if let channel {
            let isThread = channel.threadKind != nil
            if await service.channelPermission(channel: id, flag: isThread ? .sendMessagesInThreads : .sendMessages) == .denied {
                lock = .noPermission
            } else if isThread, channel.threadLocked == true,
                      await service.channelPermission(channel: id, flag: .manageThreads) == .denied {
                lock = .lockedThread
            }
        }
        if composerLocks[id] != lock { composerLocks[id] = lock }
    }
}
