import CoreAudio
import Foundation

/// A selectable audio endpoint with a stable CoreAudio UID.
public struct VoiceDevice: Identifiable, Equatable, Sendable {
    public let uid: String
    public let name: String
    public var id: String { uid }
    public init(uid: String, name: String) {
        self.uid = uid
        self.name = name
    }
}

/// One CoreAudio device reduced to the facts the pickers need.
struct VoiceDeviceRecord: Equatable, Sendable {
    let uid: String
    let name: String
    let hasInput: Bool
    let hasOutput: Bool
}

/// Lists the endpoints a call can use. Injected so tests can supply a fixed list.
public protocol VoiceDeviceListing: Sendable {
    func inputDevices() -> [VoiceDevice]
    func outputDevices() -> [VoiceDevice]
}

enum VoiceDeviceCatalog {
    /// Splits records into sorted input and output lists, dropping blank and duplicate UIDs.
    static func devices(from records: [VoiceDeviceRecord]) -> (inputs: [VoiceDevice], outputs: [VoiceDevice]) {
        var inputs: [VoiceDevice] = []
        var outputs: [VoiceDevice] = []
        var seenInputs = Set<String>()
        var seenOutputs = Set<String>()
        for record in records {
            let uid = record.uid.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !uid.isEmpty else { continue }
            let name = record.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let device = VoiceDevice(uid: uid, name: name.isEmpty ? uid : name)
            if record.hasInput, seenInputs.insert(uid).inserted { inputs.append(device) }
            if record.hasOutput, seenOutputs.insert(uid).inserted { outputs.append(device) }
        }
        return (sorted(inputs), sorted(outputs))
    }

    private static func sorted(_ devices: [VoiceDevice]) -> [VoiceDevice] {
        devices.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// Reads the device list from the CoreAudio HAL. Reports empty lists when the HAL has nothing.
public struct CoreAudioDeviceList: VoiceDeviceListing {
    public init() {}

    public func inputDevices() -> [VoiceDevice] { VoiceDeviceCatalog.devices(from: Self.records()).inputs }
    public func outputDevices() -> [VoiceDevice] { VoiceDeviceCatalog.devices(from: Self.records()).outputs }

    static func records() -> [VoiceDeviceRecord] {
        CoreAudioDevices.deviceIDs().compactMap { id in
            guard let uid = CoreAudioDevices.string(id, kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal),
                  let name = CoreAudioDevices.string(id, kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal) else { return nil }
            return VoiceDeviceRecord(uid: uid,
                                     name: name,
                                     hasInput: !CoreAudioDevices.streams(id, kAudioObjectPropertyScopeInput).isEmpty,
                                     hasOutput: !CoreAudioDevices.streams(id, kAudioObjectPropertyScopeOutput).isEmpty)
        }
    }
}

/// Thin CoreAudio HAL queries shared by enumeration and device switching.
enum CoreAudioDevices {
    static func deviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size >= UInt32(MemoryLayout<AudioDeviceID>.size) else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func string(_ id: AudioDeviceID,
                       _ selector: AudioObjectPropertySelector,
                       _ scope: AudioObjectPropertyScope) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<CFString?>.size)
        var value: CFString?
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, pointer)
        }
        guard status == noErr, let value else { return nil }
        return value as String
    }

    static func streams(_ id: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> [AudioStreamID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr,
              size >= UInt32(MemoryLayout<AudioStreamID>.size) else { return [] }
        var ids = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func deviceID(forUID uid: String) -> AudioDeviceID? {
        deviceIDs().first { string($0, kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal) == uid }
    }

    static func defaultDeviceID(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: selector,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var device = AudioDeviceID(0)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr else { return nil }
        return device
    }
}

/// Applies a selection to the audio units. A device that is gone falls back to the system
/// default for that direction; the selection itself is left untouched so the next call retries it.
struct VoiceDeviceApplier {
    private(set) var applied = VoiceDeviceSettings()
    private(set) var lastError: String?

    /// Applies the selection. Returns a message when a device could not be switched.
    mutating func apply(_ settings: VoiceDeviceSettings,
                        setInput: (String?) throws -> Void,
                        setOutput: (String?) throws -> Void) -> String? {
        var next = applied
        var failure: String?
        if settings.inputUID != applied.inputUID {
            do {
                try setInput(settings.inputUID)
                next.inputUID = settings.inputUID
            } catch VoiceAudioError.deviceUnavailable {
                // The selected device is gone: use the system default and leave the selection
                // persisted so the next call retries it.
                if (try? setInput(nil)) != nil {
                    next.inputUID = nil
                    failure = "The selected input device is unavailable. Using the system default."
                } else {
                    failure = "Could not switch the input device. Keeping the previous one."
                }
            } catch {
                failure = "Could not switch the input device. Keeping the previous one."
            }
        }
        if settings.outputUID != applied.outputUID {
            do {
                try setOutput(settings.outputUID)
                next.outputUID = settings.outputUID
            } catch VoiceAudioError.deviceUnavailable {
                if (try? setOutput(nil)) != nil {
                    next.outputUID = nil
                    failure = failure ?? "The selected output device is unavailable. Using the system default."
                } else {
                    failure = failure ?? "Could not switch the output device. Keeping the previous one."
                }
            } catch {
                failure = failure ?? "Could not switch the output device. Keeping the previous one."
            }
        }
        next.inputVolume = settings.inputVolume
        next.outputVolume = settings.outputVolume
        next.inputMode = settings.inputMode
        next.pushToTalkShortcut = settings.pushToTalkShortcut
        next.pushToTalkReleaseDelay = settings.pushToTalkReleaseDelay
        applied = next
        lastError = failure
        return failure
    }
}
