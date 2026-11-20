import SwiftUI

/// Stands in for the timeline of an age-restricted channel until the reader agrees to see it.
///
/// Discord asks once per channel and remembers the answer for the session; the account's
/// `viewNsfwGuilds` flag is what makes it permanent. The channel stays selected, so the
/// sidebar keeps showing where the reader is.
struct AgeRestrictedChannelView: View {
    var channel: Channel
    var acknowledge: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.secondary)
            Text(LocalizedString.string("chat.ageGate.title"))
                .font(.title3.weight(.semibold))
            Text(LocalizedString.string("chat.ageGate.body", channel.name))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button(LocalizedString.string("chat.ageGate.continue"), action: acknowledge)
                .buttonStyle(.borderedProminent)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(LocalizedString.string("chat.ageGate.title"))
    }
}
