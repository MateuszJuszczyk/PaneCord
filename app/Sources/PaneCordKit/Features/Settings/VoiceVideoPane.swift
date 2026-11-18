import SwiftUI

struct VoiceVideoPane: View {
    @State private var settings = VoiceDeviceSettings.load()
    @State private var inputs: [VoiceDevice] = []
    @State private var outputs: [VoiceDevice] = []
    @State private var loaded = false
    private let listing: any VoiceDeviceListing = CoreAudioDeviceList()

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
            Section(LocalizedString.string("settings.voice.inputModeSection")) {
                Picker(LocalizedString.string("settings.voice.mode"), selection: $settings.inputMode) {
                    ForEach(VoiceInputMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                TextField(LocalizedString.string("settings.voice.pushToTalkKey"), text: $settings.pushToTalkKey)
                    .disabled(settings.inputMode != .pushToTalk)
            }
            Section {
                Button(LocalizedString.string("settings.voice.reset")) { settings = VoiceDeviceSettings() }
            }
        }
        .formStyle(.grouped)
        .frame(height: 430)
        .onChange(of: settings) { settings.save() }
        .task {
            inputs = listing.inputDevices()
            outputs = listing.outputDevices()
            loaded = true
        }
    }

    /// True when a saved UID is absent from the enumerated list, for example an unplugged headset.
    private var missingSelection: Bool {
        if let uid = settings.inputUID, !inputs.contains(where: { $0.uid == uid }) { return true }
        if let uid = settings.outputUID, !outputs.contains(where: { $0.uid == uid }) { return true }
        return false
    }
}
