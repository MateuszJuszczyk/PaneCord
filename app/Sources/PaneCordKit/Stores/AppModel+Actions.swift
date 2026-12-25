/// The toolbar popovers a keyboard shortcut can open.
public enum ToolbarPopover: Sendable {
    case mentionInbox, pinnedMessages, threads
}

/// Voice controls for menu commands and recorded shortcuts.
extension AppModel {
    public var isInVoice: Bool { voice.isActive }

    public var canToggleVoiceMute: Bool { voice.canToggleMute }

    public func toggleMute() {
        guard canToggleVoiceMute else { return }
        voice.setControls(muted: !voice.muted, deafened: voice.deafened)
    }

    public func toggleDeafen() {
        voice.setControls(muted: voice.muted, deafened: !voice.deafened)
    }

    public func disconnectVoice() {
        let active = voice.channel
        voice.stop()
        if let active, isRinging(active) { enqueueRing(.stop, channel: active) }
    }

    /// Whether the open channel has pins, and threads of its own, to show.
    public var canShowPins: Bool { selectedChannelID != nil && selectedChannel?.kind.holdsPosts != true }

    public var canShowThreads: Bool {
        guard let channel = selectedChannel else { return false }
        guard let parent = channel.parentID else { return true }
        return !(channelsByGuild[channel.guildID] ?? []).contains { $0.id == parent && $0.kind != .category }
    }
}
