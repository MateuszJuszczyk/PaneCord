import CoreAudio
import Foundation

/// Watches the CoreAudio device list so a live call can re-apply its selection.
@MainActor protocol VoiceDeviceObserving: AnyObject {
    func start()
    func stop()
}

/// Reports additions and removals of audio devices from the HAL.
@MainActor final class CoreAudioDeviceObserver: VoiceDeviceObserving {
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "PaneCord.voice.devices")
    private var listener: AudioObjectPropertyListenerBlock?

    init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
    }

    func start() {
        guard listener == nil else { return }
        let handler: AudioObjectPropertyListenerBlock = { [onChange] _, _ in onChange() }
        var address = Self.address
        let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),
                                                         &address,
                                                         queue,
                                                         handler)
        guard status == noErr else { return }
        listener = handler
    }

    func stop() {
        guard let listener else { return }
        var address = Self.address
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, listener)
        self.listener = nil
    }

    private static var address: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                   mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }
}
