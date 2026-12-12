import CoreAudio
import Foundation

/// Watches the CoreAudio device list so a live call can re-apply its selection.
@MainActor protocol VoiceDeviceObserving: AnyObject {
    func start()
    func stop()
}

/// A default route can change even while both devices remain connected.
@MainActor final class CoreAudioDeviceObserver: VoiceDeviceObserving {
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "PaneCord.voice.devices")
    private var listener: AudioObjectPropertyListenerBlock?
    private var registered: [AudioObjectPropertySelector] = []

    init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
    }

    func start() {
        guard listener == nil else { return }
        let handler: AudioObjectPropertyListenerBlock = { [onChange] _, _ in onChange() }
        for selector in Self.selectors {
            var address = Self.address(selector)
            if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject),
                                                   &address, queue, handler) == noErr {
                registered.append(selector)
            }
        }
        if !registered.isEmpty { listener = handler }
    }

    func stop() {
        guard let listener else { return }
        for selector in registered {
            var address = Self.address(selector)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, listener)
        }
        registered.removeAll()
        self.listener = nil
    }

    isolated deinit { stop() }

    static let selectors = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice,
                            kAudioHardwarePropertyDefaultOutputDevice]

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector,
                                   mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }
}
