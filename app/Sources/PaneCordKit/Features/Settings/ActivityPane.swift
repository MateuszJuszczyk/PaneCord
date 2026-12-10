import SwiftUI

/// Settings → Activity: the account's own Rich Presence, edited with a live preview.
struct ActivityPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var activity = CustomActivity()

    var body: some View {
        if let presence = model.customPresence, model.currentUser != nil {
            form(presence)
                .task(id: model.currentUser?.id) { activity = presence.draft }
        } else {
            ContentUnavailableView(LocalizedString.string("app.settings.signInRequired"),
                                   systemImage: "person.crop.circle")
        }
    }

    private func form(_ presence: CustomPresence) -> some View {
        Form {
            richPresenceIPCSection
            spotifySection
            Section(LocalizedString.string("activity.custom.preview")) {
                if activity.name.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text(LocalizedString.string("activity.custom.previewEmpty"))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    RichActivityBlock(activity: activity.preview)
                    Text(LocalizedString.string("activity.custom.previewImages"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section(LocalizedString.string("activity.custom.section")) {
                Picker(LocalizedString.string("activity.custom.type"), selection: $activity.kind) {
                    ForEach(CustomActivity.Kind.allCases) { Text($0.title).tag($0) }
                }
                field("activity.custom.name", $activity.name)
                field("activity.custom.details", $activity.details)
                field("activity.custom.state", $activity.state)
                if activity.kind == .streaming {
                    field("activity.custom.streamURL", $activity.streamURL)
                }
                Picker(LocalizedString.string("activity.custom.timer"), selection: $activity.timer) {
                    ForEach(CustomActivity.Timer.allCases) { Text($0.title).tag($0) }
                }
                if activity.timer == .range {
                    DatePicker(LocalizedString.string("activity.custom.start"), selection: $activity.start)
                    DatePicker(LocalizedString.string("activity.custom.end"), selection: $activity.end,
                               in: activity.start...)
                }
                LabeledContent(LocalizedString.string("activity.custom.party")) {
                    HStack(spacing: 6) {
                        number("activity.custom.partyCurrent", $activity.partyCurrent)
                        Text("/").foregroundStyle(.secondary).accessibilityHidden(true)
                        number("activity.custom.partyMax", $activity.partyMax)
                    }
                }
            }
            Section(LocalizedString.string("activity.custom.images")) {
                field("activity.custom.applicationID", $activity.applicationID)
                field("activity.custom.largeImage", $activity.largeImage)
                field("activity.custom.largeText", $activity.largeText)
                field("activity.custom.smallImage", $activity.smallImage)
                field("activity.custom.smallText", $activity.smallText)
                Text(LocalizedString.string("activity.custom.imagesNote"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(LocalizedString.string("activity.custom.buttons")) {
                ForEach(activity.buttons.indices, id: \.self) { index in
                    field("activity.custom.buttonLabel", $activity.buttons[index].label)
                    field("activity.custom.buttonURL", $activity.buttons[index].url)
                }
            }
            Section {
                HStack {
                    Label(LocalizedString.string(presence.isEnabled ? "activity.custom.sharing"
                                                 : "activity.custom.notSharing"),
                          systemImage: presence.isEnabled ? "dot.radiowaves.left.and.right" : "pause.circle")
                        .foregroundStyle(.secondary)
                        .contentTransition(.opacity)
                    if presence.isApplying { ProgressView().controlSize(.small) }
                    Spacer()
                    if presence.isEnabled {
                        Button(LocalizedString.string("activity.custom.stop")) {
                            Task { await presence.stop() }
                        }
                        .disabled(presence.isApplying)
                    }
                    Button(LocalizedString.string(presence.isEnabled ? "activity.custom.update"
                                                  : "activity.custom.share")) {
                        Task { await presence.start(activity) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(presence.isApplying || activity.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let error = presence.error {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                if model.userSettings?.showCurrentGame == false {
                    Text(LocalizedString.string("activity.custom.sharingOff"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .animation(reduceMotion ? nil : .paneStandard, value: activity.kind)
        .animation(reduceMotion ? nil : .paneStandard, value: activity.timer)
        .animation(reduceMotion ? nil : .paneStandard, value: presence.isEnabled)
        .animation(reduceMotion ? nil : .paneStandard, value: presence.error)
    }

    /// Whether local apps (games, music players) may publish Rich Presence over the
    /// `discord-ipc-N` sockets, and where the listener is bound while it runs.
    @ViewBuilder private var richPresenceIPCSection: some View {
        if let ipc = model.richPresenceIPC {
            Section(LocalizedString.string("activity.ipc.section")) {
                Toggle(LocalizedString.string("activity.ipc.allowApps"),
                       isOn: Binding(get: { ipc.enabled },
                                     set: { value in Task { await ipc.setEnabled(value) } }))
                if ipc.enabled, let path = ipc.socketPath {
                    Text(LocalizedString.string("activity.ipc.listening", path))
                        .font(.caption).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .contentTransition(.opacity)
                        .accessibilityElement(children: .combine)
                }
                Text(LocalizedString.string("activity.ipc.note"))
                    .font(.caption).foregroundStyle(.secondary)
                if let error = ipc.errorMessage {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: ipc.socketPath)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: ipc.errorMessage)
        }
    }

    /// Linked/local Spotify playback as a Listening to Spotify presence.
    @ViewBuilder private var spotifySection: some View {
        if let spotify = model.spotifyPresence {
            Section(LocalizedString.string("activity.spotify.section")) {
                Toggle(LocalizedString.string("activity.spotify.showAsStatus"),
                       isOn: Binding(get: { spotify.enabled },
                                     set: { value in Task { await spotify.setEnabled(value) } }))
                if !spotify.enabled, !spotify.hasStoredChoice, !spotify.hasLinkedConnection {
                    Text(LocalizedString.string("activity.spotify.localDefaultOff"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let track = spotify.currentTrack {
                    Text(LocalizedString.string("activity.spotify.nowPlaying", track.title,
                                                track.artists.joined(separator: ", ")))
                        .font(.caption).foregroundStyle(.secondary)
                        .contentTransition(.opacity)
                        .accessibilityElement(children: .combine)
                }
                if model.currentUser?.status == .offline {
                    Text(LocalizedString.string("activity.spotify.hiddenWhileInvisible"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(LocalizedString.string("activity.spotify.note"))
                    .font(.caption).foregroundStyle(.secondary)
                if let error = spotify.error {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }
            .animation(reduceMotion ? nil : .paneStandard, value: spotify.currentTrack?.trackID)
            .animation(reduceMotion ? nil : .paneStandard, value: spotify.error)
        }
    }

    private func field(_ key: String, _ text: Binding<String>) -> some View {
        TextField(LocalizedString.string(key), text: text)
    }

    private func number(_ key: String, _ value: Binding<Int>) -> some View {
        TextField(LocalizedString.string(key), value: value, format: .number)
            .labelsHidden()
            .frame(width: 60)
    }
}
