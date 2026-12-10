import Foundation

/// The bridge between the chat and `PluginHost`: what a hook needs to know about a channel,
/// and the send/edit entry points the composer calls.
extension AppModel {
    /// Where a message to this channel goes and what the account may do there. A permission
    /// the projection cannot answer yet counts as granted, so an incomplete member list
    /// does not rewrite emoji the account may well be allowed to use.
    func pluginChannelContext(for channel: Snowflake) async -> PluginChannelContext {
        let guild = guild(owningChannel: channel)
        let premium = await service.accountPremiumType() ?? 0
        var permissions: PluginPermissions = []
        if guild != nil {
            let checks: [(PermissionFlag, PluginPermissions)] = [
                (.embedLinks, .embedLinks), (.attachFiles, .attachFiles),
                (.useExternalEmojis, .useExternalEmojis), (.useExternalStickers, .useExternalStickers),
            ]
            for (flag, permission) in checks where await service.channelPermission(channel: channel, flag: flag) != .denied {
                permissions.insert(permission)
            }
        }
        let media = PluginHost.shared.media
        return PluginChannelContext(channelID: channel, guildID: guild, premiumType: premium, permissions: permissions,
                                    emoji: media.emoji, stickers: media.stickers)
    }

    /// Runs the enabled plugins' send hooks. Nil means a plugin stopped the message and
    /// already told the user why; the draft should stay as it is.
    func applyPluginSendHooks(_ message: OutgoingMessage, channel: Snowflake) async -> OutgoingMessage? {
        let host = PluginHost.shared
        guard host.hasActivePlugins else { return message }
        return await host.prepareSend(message, context: await pluginChannelContext(for: channel))
    }

    /// Runs the enabled plugins' edit hooks. Nil means the edit was cancelled.
    /// Link cleaning runs first, exactly as on the send path (`outgoingText` cleans before
    /// the send hooks): an edit must not reintroduce tracking parameters a send strips.
    func applyPluginEditHooks(_ content: String, channel: Snowflake, defaults: UserDefaults = .standard) async -> String? {
        let cleaned = LinkCleaner.cleanIfEnabled(content, defaults: defaults)
        let host = PluginHost.shared
        guard host.hasActivePlugins else { return cleaned }
        return await host.prepareEdit(cleaned, context: await pluginChannelContext(for: channel))
    }
}

extension PermissionFlag {
    /// Only read by plugin hooks; the overwrite editor does not offer these.
    static let useExternalEmojis = PermissionFlag(bit: 1 << 18, key: "useExternalEmojis")
    static let useExternalStickers = PermissionFlag(bit: 1 << 37, key: "useExternalStickers")
}
