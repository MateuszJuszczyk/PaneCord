import SwiftUI

/// The prompt for a direct-message call that is ringing this account. Discord rings every
/// member of a group conversation, so the banner names the conversation rather than a caller.
public struct IncomingCallBanner: View {
    private let channel: PrivateChannel
    private let answer: () -> Void
    private let decline: () -> Void

    public init(channel: PrivateChannel, answer: @escaping () -> Void, decline: @escaping () -> Void) {
        self.channel = channel
        self.answer = answer
        self.decline = decline
    }

    public var body: some View {
        let name = channel.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let incoming = LocalizedString.string("sidebar.dm.callIncoming")
        HStack(spacing: 10) {
            if let user = channel.recipients.first, !channel.isGroup {
                AvatarView(user: user, size: 26, showsStatus: false, statusRing: .clear)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "phone.arrow.down.left")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(name.isEmpty ? incoming : name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                if !name.isEmpty {
                    Text(incoming)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .accessibilityHidden(true)
            Spacer(minLength: 8)
            Button(LocalizedString.string("call.decline"), systemImage: "phone.down.fill", role: .destructive) { decline() }
                .labelStyle(.iconOnly)
                .help(LocalizedString.string("call.decline"))
            Button(LocalizedString.string("call.answer"), systemImage: "phone.fill") { answer() }
                .labelStyle(.iconOnly)
                .help(LocalizedString.string("call.answer"))
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 7)
        .frame(maxWidth: 320)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name.isEmpty ? incoming : LocalizedString.string("call.incomingFrom", name))
    }
}
