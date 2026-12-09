import Foundation
import Testing
@testable import PaneCordKit

private struct FixedDeviceList: VoiceDeviceListing {
    let inputs: [VoiceDevice]
    let outputs: [VoiceDevice]
    func inputDevices() -> [VoiceDevice] { inputs }
    func outputDevices() -> [VoiceDevice] { outputs }
}

private struct DeviceSwitchFailure: Error {}

@Test func voiceDeviceSettingsRoundTripThroughDefaults() throws {
    let suite = "PaneCord.VoiceDeviceTests.\(UUID().uuidString)"
    let store = try #require(UserDefaults(suiteName: suite))
    defer { store.removePersistentDomain(forName: suite) }
    var settings = VoiceDeviceSettings()
    settings.inputUID = "BuiltInMic"
    settings.outputUID = "BuiltInSpeaker"
    settings.inputVolume = 0.4
    settings.outputVolume = 0.8
    settings.inputMode = .pushToTalk
    settings.pushToTalkShortcut = PushToTalkShortcut.legacy("Option")
    settings.noiseSuppression = .off
    settings.voiceActivityThreshold = -30
    settings.save(to: store)
    #expect(VoiceDeviceSettings.load(from: store) == settings)
    VoiceDeviceSettings().save(to: store)
    #expect(VoiceDeviceSettings.load(from: store) == VoiceDeviceSettings())
}

@Test func voiceDeviceSettingsTolerantDecoding() throws {
    let defaults = VoiceDeviceSettings()
    #expect(defaults.inputUID == nil && defaults.outputUID == nil)
    #expect(defaults.inputVolume == 1 && defaults.outputVolume == 1)
    #expect(defaults.inputMode == .voiceActivity)
    let decoded = try JSONDecoder().decode(VoiceDeviceSettings.self,
                                           from: Data(#"{"inputMode":"future","inputVolume":4.5,"outputVolume":-2,"pushToTalkKey":""}"#.utf8))
    #expect(decoded.inputMode == .voiceActivity)
    #expect(decoded.inputVolume == VoiceDeviceSettings.maximumLevel)
    #expect(decoded.outputVolume == 0)
    #expect(decoded.pushToTalkShortcut == .control, "an empty legacy key name keeps the default")
    let partial = try JSONDecoder().decode(VoiceDeviceSettings.self, from: Data(#"{"inputUID":"Mic"}"#.utf8))
    #expect(partial.inputUID == "Mic" && partial.outputUID == nil)
    #expect(partial.inputVolume == 1 && partial.inputMode == .voiceActivity)
}

@Test func voiceDeviceCatalogMapsRecords() {
    let records = [
        VoiceDeviceRecord(uid: "mic", name: "Studio Mic", hasInput: true, hasOutput: false),
        VoiceDeviceRecord(uid: "speaker", name: "Desk Speakers", hasInput: false, hasOutput: true),
        VoiceDeviceRecord(uid: "duplex", name: "Headset", hasInput: true, hasOutput: true),
        VoiceDeviceRecord(uid: "duplex", name: "Headset", hasInput: true, hasOutput: true),
        VoiceDeviceRecord(uid: "   ", name: "Nameless", hasInput: true, hasOutput: true),
        VoiceDeviceRecord(uid: "anon", name: "", hasInput: true, hasOutput: false),
    ]
    let devices = VoiceDeviceCatalog.devices(from: records)
    #expect(devices.inputs.map(\.uid) == ["anon", "duplex", "mic"])
    #expect(devices.outputs.map(\.uid) == ["speaker", "duplex"])
    #expect(devices.inputs.first?.name == "anon")
    #expect(devices.outputs.first?.name == "Desk Speakers")
}

@Test func voiceDeviceCatalogHandlesEmptyAndInjectedLists() {
    let empty = VoiceDeviceCatalog.devices(from: [])
    #expect(empty.inputs.isEmpty && empty.outputs.isEmpty)
    let listing = FixedDeviceList(inputs: [VoiceDevice(uid: "mic", name: "Mic")],
                                  outputs: [VoiceDevice(uid: "spk", name: "Speakers")])
    #expect(listing.inputDevices().map(\.uid) == ["mic"])
    #expect(listing.outputDevices().map(\.uid) == ["spk"])
    #expect(listing.inputDevices().first?.name == "Mic")
}

@Test func failedDeviceSwitchKeepsPreviousSelection() {
    var applier = VoiceDeviceApplier()
    var settings = VoiceDeviceSettings()
    settings.inputUID = "mic-a"
    settings.outputUID = "spk-a"
    var appliedInputs: [String?] = []
    #expect(applier.apply(settings, setInput: { appliedInputs.append($0) }, setOutput: { _ in }) == nil)
    #expect(applier.applied.inputUID == "mic-a")
    #expect(applier.applied.outputUID == "spk-a")
    #expect(applier.lastError == nil)

    settings.inputUID = "mic-b"
    settings.outputUID = "spk-b"
    settings.inputVolume = 0.5
    let message = applier.apply(settings,
                                setInput: { _ in throw DeviceSwitchFailure() },
                                setOutput: { _ in throw DeviceSwitchFailure() })
    #expect(message != nil)
    #expect(applier.applied.inputUID == "mic-a")
    #expect(applier.applied.outputUID == "spk-a")
    #expect(applier.applied.inputVolume == 0.5)
    #expect(applier.lastError == message)
    #expect(appliedInputs == ["mic-a"])
}
