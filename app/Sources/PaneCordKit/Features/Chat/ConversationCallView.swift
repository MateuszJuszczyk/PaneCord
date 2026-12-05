import SwiftUI

struct ConversationCallButton: View {
    @Environment(AppModel.self) private var model
    let channel: PrivateChannel

    var body: some View {
        let active = model.voice.channel == channel.id
        let call = model.dmCall(channel: channel.id)
        let key = active ? "voice.panel.disconnect" : call == nil ? "chat.header.startCall" : "sidebar.dm.joinCall"
        let label = LocalizedString.string(key)
        Button(label, systemImage: active ? "phone.down.fill" : "phone.fill") {
            if active {
                model.leavePrivateCall(channel.id)
            } else {
                model.startPrivateCall(channel)
            }
        }
        .labelStyle(.iconOnly)
        .help(label)
        .accessibilityLabel(label)
        .disabled(!active && (!model.voice.isAvailable || call?.unavailable == true))
    }
}

/// A call surface in the conversation. The account-scoped controller owns media and lifetime.
struct ConversationCallView: View {
    @Environment(AppModel.self) private var model
    let channel: PrivateChannel

    var body: some View {
        let voice = model.voice
        let active = voice.channel == channel.id
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(channel.displayName, systemImage: "phone.fill")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if active {
                    Button(LocalizedString.string(voice.muted ? "sidebar.panel.unmute" : "sidebar.panel.mute"),
                           systemImage: voice.muted ? "mic.slash.fill" : "mic.fill") {
                        voice.setControls(muted: !voice.muted, deafened: voice.deafened)
                    }
                    .labelStyle(.iconOnly)
                    .disabled(!voice.canPreview)
                    Button(LocalizedString.string(voice.deafened ? "sidebar.panel.undeafen" : "sidebar.panel.deafen"),
                           systemImage: voice.deafened ? "speaker.slash.fill" : "headphones") {
                        voice.setControls(muted: voice.muted, deafened: !voice.deafened)
                    }
                    .labelStyle(.iconOnly)
                    .disabled(!voice.canPreview)
                    if model.isRinging(channel.id) {
                        Button(LocalizedString.string("chat.header.stopRinging")) {
                            Task { await model.stopRinging(channel.id) }
                        }
                    }
                }
                ConversationCallButton(channel: channel)
            }
            if active {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(voice.participants) { participant in
                            let name = displayName(participant.user)
                            Label(name, systemImage: participant.selfMuted || participant.muted ? "mic.slash" : "person.circle.fill")
                                .font(.caption)
                                .foregroundStyle(participant.speaking ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                                .lineLimit(1)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.quaternary, in: Capsule())
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .frame(height: 26)
                if !voice.videoTiles.isEmpty || voice.screenTile != nil {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            if let tile = voice.screenTile {
                                VideoTile(name: displayName(tile.user), buffer: tile.buffer, fitsContent: true)
                                    .frame(width: 212)
                            }
                            ForEach(voice.videoTiles) { tile in
                                VideoTile(name: displayName(tile.user), buffer: tile.buffer)
                                    .frame(width: 160)
                            }
                        }
                    }
                    .frame(height: 110)
                }
            }
            if active || voice.failedChannel == channel.id, let error = voice.error ?? (active ? model.ringError : nil) {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial)
        .accessibilityElement(children: .contain)
    }

    private var status: String {
        if model.voice.failedChannel == channel.id { return LocalizedString.string("call.failed") }
        if model.voice.channel == channel.id {
            if model.isRinging(channel.id), model.dmCall(channel: channel.id)?.ringing.isEmpty != true {
                return LocalizedString.string("call.ringing")
            }
            if !model.voice.canPreview { return LocalizedString.string("call.connecting") }
        }
        return LocalizedString.string("sidebar.dm.callActive")
    }

    private func displayName(_ id: Snowflake) -> String {
        model.knownUser(id)?.displayName ?? channel.recipients.first { $0.id == id }?.displayName ?? String(id)
    }
}
