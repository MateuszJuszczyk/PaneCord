import SwiftUI

struct VoiceVideoPane: View {
    @State private var settings = VoiceDeviceSettings.load()
    @State private var inputs: [VoiceDevice] = []
    @State private var outputs: [VoiceDevice] = []
    @State private var loaded = false
    private let listing: any VoiceDeviceListing = CoreAudioDeviceList()

    var body: some View {
        Form {
            Section("Devices") {
                Picker("Input device", selection: $settings.inputUID) {
                    Text("System Default").tag(String?.none)
                    ForEach(inputs) { Text($0.name).tag(String?.some($0.uid)) }
                }
                Picker("Output device", selection: $settings.outputUID) {
                    Text("System Default").tag(String?.none)
                    ForEach(outputs) { Text($0.name).tag(String?.some($0.uid)) }
                }
                if loaded, inputs.isEmpty || outputs.isEmpty {
                    Text("No audio devices were reported by the system. The system default is used.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if missingSelection {
                    Text("A selected device is not connected. The system default is used until it returns.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("Device switching applies immediately while connected, and on the next connection otherwise.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Volume") {
                LabeledContent("Input volume") {
                    HStack(spacing: 8) {
                        Slider(value: $settings.inputVolume, in: 0...1)
                        Text(settings.inputVolume, format: .percent.precision(.fractionLength(0)))
                            .monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
                LabeledContent("Output volume") {
                    HStack(spacing: 8) {
                        Slider(value: $settings.outputVolume, in: 0...1)
                        Text(settings.outputVolume, format: .percent.precision(.fractionLength(0)))
                            .monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
            }
            Section("Input mode") {
                Picker("Mode", selection: $settings.inputMode) {
                    ForEach(VoiceInputMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                TextField("Push-to-talk key", text: $settings.pushToTalkKey)
                    .disabled(settings.inputMode != .pushToTalk)
            }
            Section {
                Button("Reset to Defaults") { settings = VoiceDeviceSettings() }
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
