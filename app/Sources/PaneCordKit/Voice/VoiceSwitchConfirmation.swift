import SwiftUI

/// Asks before leaving the current call for another one. The new join starts only after the
/// leave has been sent; see `VoiceController.confirmSwitch()`.
private struct VoiceSwitchConfirmation: ViewModifier {
    let voice: VoiceController

    func body(content: Content) -> some View {
        content.alert(
            LocalizedString.string("voice.switch.title"),
            isPresented: Binding(get: { voice.pendingSwitch != nil },
                                 set: { if !$0 { voice.cancelSwitch() } }),
            presenting: voice.pendingSwitch
        ) { _ in
            Button(LocalizedString.string("voice.switch.confirm")) { voice.confirmSwitch() }
                .keyboardShortcut(.defaultAction)
            Button(LocalizedString.string("common.cancel"), role: .cancel) { voice.cancelSwitch() }
        } message: { request in
            Text(LocalizedString.string("voice.switch.message", voice.channelName, request.name))
        }
    }
}

extension View {
    func voiceSwitchConfirmation(_ voice: VoiceController) -> some View {
        modifier(VoiceSwitchConfirmation(voice: voice))
    }
}
