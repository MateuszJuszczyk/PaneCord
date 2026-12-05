import AppKit
import SwiftUI

struct VoiceVideoPane: View {
    @Environment(AppModel.self) private var model
    @State private var settings = VoiceDeviceSettings.load()
    @State private var inputs: [VoiceDevice] = []
    @State private var outputs: [VoiceDevice] = []
    @State private var loaded = false
    @State private var microphoneTest = VoiceMicrophoneTest()
    @State private var microphoneTestWindowNumber: Int?
    /// The account's idle timeout, seeded from the model once and saved explicitly. It is
    /// not part of `VoiceDeviceSettings`, which is local to this machine.
    @State private var idleSeconds: UInt32?
    private let listing: any VoiceDeviceListing = CoreAudioDeviceList()

    /// The whole minutes the picker offers, in seconds.
    private static let idleMinutes: [UInt32] = [1, 5, 15, 30, 60]

    var body: some View {
        Form {
            Section(LocalizedString.string("settings.voice.devicesSection")) {
                Picker(LocalizedString.string("settings.voice.inputDevice"), selection: $settings.inputUID) {
                    Text(LocalizedString.string("settings.voice.systemDefault")).tag(String?.none)
                    ForEach(inputs) { Text($0.name).tag(String?.some($0.uid)) }
                }
                Picker(LocalizedString.string("settings.voice.outputDevice"), selection: $settings.outputUID) {
                    Text(LocalizedString.string("settings.voice.systemDefault")).tag(String?.none)
                    ForEach(outputs) { Text($0.name).tag(String?.some($0.uid)) }
                }
                if loaded, inputs.isEmpty || outputs.isEmpty {
                    Text(LocalizedString.string("settings.voice.noDevices"))
                        .font(.caption).foregroundStyle(.secondary)
                } else if missingSelection {
                    Text(LocalizedString.string("settings.voice.missingDevice"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(LocalizedString.string("settings.voice.switchingNote"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(LocalizedString.string("settings.voice.volumeSection")) {
                LabeledContent(LocalizedString.string("settings.voice.inputVolume")) {
                    HStack(spacing: 8) {
                        Slider(value: $settings.inputVolume, in: 0...1)
                        Text(settings.inputVolume, format: .percent.precision(.fractionLength(0)))
                            .monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
                LabeledContent(LocalizedString.string("settings.voice.outputVolume")) {
                    HStack(spacing: 8) {
                        Slider(value: $settings.outputVolume, in: 0...1)
                        Text(settings.outputVolume, format: .percent.precision(.fractionLength(0)))
                            .monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
            }
            MicrophoneTestSection(test: microphoneTest, inCall: model.voice.isActive, start: startMicrophoneTest)
            Section(LocalizedString.string("settings.voice.inputModeSection")) {
                Picker(LocalizedString.string("settings.voice.mode"), selection: $settings.inputMode) {
                    ForEach(VoiceInputMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                TextField(LocalizedString.string("settings.voice.pushToTalkKey"), text: $settings.pushToTalkKey)
                    .disabled(settings.inputMode != .pushToTalk)
            }
            Section(LocalizedString.string("settings.voice.idleSection")) {
                Picker(LocalizedString.string("settings.voice.idleTimeout"),
                       selection: $idleSeconds) {
                    ForEach(idleChoices, id: \.self) { seconds in
                        Text(Self.idleLabel(seconds)).tag(UInt32?.some(seconds))
                    }
                }
                .disabled(model.isSavingVoiceSettings || model.voiceSettings == nil)
                Text(LocalizedString.string("settings.voice.idleNote"))
                    .font(.caption).foregroundStyle(.secondary)
                Button(model.isSavingVoiceSettings
                       ? LocalizedString.string("settings.common.saving")
                       : LocalizedString.string("settings.voice.idleSave")) {
                    Task { await saveIdleTimeout() }
                }
                .disabled(model.isSavingVoiceSettings || model.voiceSettings == nil
                          || idleSeconds == nil)
                if let error = model.voiceSettingsError {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                Button(LocalizedString.string("settings.voice.reset")) { settings = VoiceDeviceSettings() }
            }
        }
        .formStyle(.grouped)
        .frame(height: 430)
        .onChange(of: settings) { settings.save() }
        .onChange(of: settings.inputUID) { microphoneTest.stop() }
        .onChange(of: settings.inputVolume) { microphoneTest.gain = settings.inputVolume }
        .onChange(of: model.voice.isActive) { _, inCall in
            if inCall { microphoneTest.stop() }
        }
        .onDisappear { microphoneTest.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
            if let window = notification.object as? NSWindow, window.windowNumber == microphoneTestWindowNumber {
                microphoneTest.stop()
                microphoneTestWindowNumber = nil
            }
        }
        .task {
            inputs = listing.inputDevices()
            outputs = listing.outputDevices()
            loaded = true
        }
        .task { await model.loadVoiceSettings() }
        .task(id: model.voiceSettings) { seedIdleTimeout() }
    }

    private func startMicrophoneTest() {
        guard let window = NSApp.keyWindow else { return }
        microphoneTestWindowNumber = window.windowNumber
        microphoneTest.gain = settings.inputVolume
        microphoneTest.start(inputUID: settings.inputUID) { [weak window, voice = model.voice] in
            window?.isVisible == true && !voice.isActive
        }
    }

    /// The standard minutes plus whatever the account already holds, so a value set on
    /// another device is shown rather than silently dropped from the picker.
    private var idleChoices: [UInt32] {
        let standard = Self.idleMinutes.map { $0 * 60 }
        guard let current = model.voiceSettings?.idleTimeout,
              !standard.contains(current) else { return standard }
        return (standard + [current]).sorted()
    }

    private static func idleLabel(_ seconds: UInt32) -> String {
        LocalizedString.string("settings.voice.idleMinutes", Int(seconds / 60))
    }

    /// Seeds the control once per loaded shape, so a projection refresh cannot overwrite an
    /// edit in progress.
    private func seedIdleTimeout() {
        guard let current = model.voiceSettings else { return }
        idleSeconds = current.idleTimeout
    }

    private func saveIdleTimeout() async {
        guard let seconds = idleSeconds else { return }
        await model.saveVoiceIdleTimeout(seconds)
    }

    /// True when a saved UID is absent from the enumerated list, for example an unplugged headset.
    private var missingSelection: Bool {
        if let uid = settings.inputUID, !inputs.contains(where: { $0.uid == uid }) { return true }
        if let uid = settings.outputUID, !outputs.contains(where: { $0.uid == uid }) { return true }
        return false
    }
}

private struct MicrophoneTestSection: View {
    let test: VoiceMicrophoneTest
    let inCall: Bool
    let start: () -> Void

    var body: some View {
        Section(LocalizedString.string("settings.voice.micTest.section")) {
            if test.state == .running {
                Gauge(value: test.level) {
                    Text(LocalizedString.string("settings.voice.micTest.level"))
                }
                .gaugeStyle(.linearCapacity)
            }
            if test.isActive {
                Button(LocalizedString.string("settings.voice.micTest.stop")) { test.stop() }
            } else {
                Button(LocalizedString.string("settings.voice.micTest.start"), action: start)
                    .disabled(inCall)
            }
            if let message {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var message: String? {
        if inCall { return LocalizedString.string("settings.voice.micTest.inCall") }
        switch test.state {
        case .permissionDenied: return LocalizedString.string("settings.voice.micTest.permission")
        case .unavailable: return LocalizedString.string("settings.voice.micTest.unavailable")
        default: return nil
        }
    }
}
