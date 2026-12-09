import Foundation

struct ComposerFormatRequest: Equatable {
    let style: ComposerFormatStyle
    let nonce = UUID()
}

extension AppModel {
    /// Asks the focused composer to apply a Discord markdown style to its selection. The menu
    /// bar's Format commands use this, since the menu cannot reach the text field itself.
    public func requestComposerFormat(_ style: ComposerFormatStyle) {
        composerFormat = ComposerFormatRequest(style: style)
    }
}
