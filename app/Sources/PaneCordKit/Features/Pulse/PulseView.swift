import SwiftUI

/// The Pulse idle screen: a calm overview meant to sit open on a second monitor. Who waits for
/// an answer, where the user was last, and what friends do right now. Every number on it comes
/// from live state or local history; nothing is fetched in bulk.
struct PulseView: View {
    @Environment(AppModel.self) private var model
    @State private var isTwoColumn = true

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let snapshot = model.pulseSnapshot
            let now = context.date
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    PulseHeader(summary: snapshot.summary, now: now, isWide: isTwoColumn)
                    columns(snapshot, now: now)
                    PulseFooter(noisy: snapshot.noisy, fading: snapshot.fading)
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .frame(maxWidth: 1100)
                .frame(maxWidth: .infinity)
            }
            .scrollContentBackground(.hidden)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= PulseMetrics.twoColumnWidth } action: { twoColumn in
            if isTwoColumn != twoColumn { isTwoColumn = twoColumn }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(LocalizedString.string("pulse.title"))
    }

    /// The user's own things on the left, other people on the right.
    @ViewBuilder
    private func columns(_ snapshot: PulseSnapshot, now: Date) -> some View {
        let left = !snapshot.waiting.isEmpty || !snapshot.aboutYou.isEmpty || !snapshot.recent.isEmpty
        let right = !snapshot.voice.isEmpty || !snapshot.active.isEmpty
        if left || right {
            let layout = isTwoColumn && left && right
                ? AnyLayout(HStackLayout(alignment: .top, spacing: PulseMetrics.gutter))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 24))
            layout {
                if left {
                    VStack(alignment: .leading, spacing: 24) {
                        if !snapshot.waiting.isEmpty { PulseWaitingSection(items: snapshot.waiting, now: now) }
                        if !snapshot.aboutYou.isEmpty { PulseAboutYouSection(items: snapshot.aboutYou, now: now) }
                        if !snapshot.recent.isEmpty { PulseContinueSection(places: snapshot.recent, now: now) }
                    }
                    .frame(maxWidth: .infinity, alignment: .top)
                }
                if right {
                    VStack(alignment: .leading, spacing: 24) {
                        if !snapshot.voice.isEmpty { PulseVoiceSection(rooms: snapshot.voice) }
                        if !snapshot.active.isEmpty { PulseActivitySection(people: snapshot.active, now: now) }
                    }
                    .frame(maxWidth: .infinity, alignment: .top)
                }
            }
        }
    }
}

// MARK: - Header

private struct PulseHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(NavigationShortcuts.self) private var shortcuts: NavigationShortcuts?
    var summary: String
    var now: Date
    var isWide: Bool

    var body: some View {
        let layout = isWide ? AnyLayout(HStackLayout(alignment: .center, spacing: PulseMetrics.gutter))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
        layout {
            VStack(alignment: .leading, spacing: 4) {
                Text(greeting)
                    .font(.system(size: 26, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(summary)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .contentTransition(.numericText())
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            search.frame(maxWidth: isWide ? 320 : .infinity)
        }
        .accessibilityElement(children: .contain)
    }

    /// Looks like the field it opens.
    private var search: some View {
        Button { model.isQuickSwitcherPresented = true } label: {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.callout.weight(.medium))
                Text(LocalizedString.string("sidebar.finder.placeholder")).lineLimit(1)
                Spacer(minLength: 0)
                if let chord = shortcuts?[.quickSwitcher], chord.isAssigned { Text(chord.display).font(.callout) }
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(.primary.opacity(0.07), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plainHand)
        .accessibilityHint(LocalizedString.string("sidebar.finder.hint"))
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: now)
        let key = switch hour {
        case 5..<12: "pulse.greeting.morning"
        case 12..<18: "pulse.greeting.afternoon"
        case 18..<23: "pulse.greeting.evening"
        default: "pulse.greeting.night"
        }
        let name = model.currentUser?.displayName ?? ""
        return name.isEmpty ? LocalizedString.string(key + ".bare") : LocalizedString.string(key, name)
    }
}
