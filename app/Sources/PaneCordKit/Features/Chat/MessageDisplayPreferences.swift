import Foundation

/// The account's message-display choices, resolved to concrete booleans.
///
/// Discord stores these on the account (`PATCH /users/@me/settings`) and every client is
/// expected to honour them. `UserSettings` keeps them optional because a settings payload
/// may omit a field; this type fills the gaps with the official client's defaults so the
/// row never has to ask whether a value was reported.
struct MessageDisplayPreferences: Equatable, Sendable {
    /// Draw link, image and rich previews under the body.
    var showsEmbeds: Bool
    /// Draw image and video attachments inline. File, voice and other attachments keep
    /// their card either way.
    var showsInlineMedia: Bool
    /// Let animated images play. When false the first frame is drawn instead.
    var playsGIFs: Bool
    /// Let animated custom emoji and stickers play.
    var animatesEmoji: Bool
    /// `PluginHost.displayRevision` when the row was built, so toggling a plugin that
    /// changes how messages draw re-measures the rows.
    var pluginRevision = 0

    init(showsEmbeds: Bool = true, showsInlineMedia: Bool = true,
         playsGIFs: Bool = true, animatesEmoji: Bool = true) {
        self.showsEmbeds = showsEmbeds
        self.showsInlineMedia = showsInlineMedia
        self.playsGIFs = playsGIFs
        self.animatesEmoji = animatesEmoji
    }

    /// Reads the account settings, defaulting every unreported field to the official
    /// client's behaviour.
    init(_ settings: UserSettings?) {
        self.init(showsEmbeds: settings?.renderEmbeds ?? true,
                  showsInlineMedia: settings?.inlineAttachmentMedia ?? true,
                  playsGIFs: settings?.gifAutoPlay ?? true,
                  animatesEmoji: settings?.animateEmoji ?? true)
    }
}

/// The parts of a row's context that change its height. A row is re-measured only when
/// this value changes, so every flag that adds or removes a block belongs here.
struct RowLayoutKey: Hashable {
    var density: Density
    var showsEmbeds: Bool
    var showsInlineMedia: Bool
    var pluginRevision = 0
    var type: TypographyStyle
    /// The words around a message have another length in another language.
    var language = LocalizedString.override

    init(density: Density, showsEmbeds: Bool = true, showsInlineMedia: Bool = true,
         type: TypographyStyle = TypographyStyle()) {
        self.type = type
        self.density = density
        self.showsEmbeds = showsEmbeds
        self.showsInlineMedia = showsInlineMedia
    }

    init(density: Density, display: MessageDisplayPreferences, type: TypographyStyle = TypographyStyle(),
         language: String? = LocalizedString.override) {
        self.init(density: density, showsEmbeds: display.showsEmbeds,
                  showsInlineMedia: display.showsInlineMedia, type: type)
        pluginRevision = display.pluginRevision
        self.language = language
    }
}
