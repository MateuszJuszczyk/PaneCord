import SwiftUI

/// The Pulse idle screen: a calm overview meant to sit open on a second monitor. Every number
/// on it comes from live state or local history; nothing is fetched in bulk.
struct PulseView: View {
    @Environment(AppModel.self) private var model
    @State private var isTwoColumn = true

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let snapshot = model.pulseSnapshot
            let now = context.date
            ScrollView {
                VStack(alignment: .leading, spacing: PulseMetrics.gutter) {
                    PulseHero(snapshot: snapshot, now: now)
                        .padding(.vertical, snapshot.isCalm ? 72 : 8)
                    columns(snapshot, now: now)
                    if !snapshot.active.isEmpty { PulseActivityStrip(people: snapshot.active) }
                    if !snapshot.noisy.isEmpty || !snapshot.fading.isEmpty {
                        PulseFooter(noisy: snapshot.noisy, fading: snapshot.fading)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .frame(maxWidth: 1100)
                .frame(maxWidth: .infinity)
            }
            .scrollContentBackground(.hidden)
            .paneMotion(value: snapshot.isCalm, duration: 0.24)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= PulseMetrics.twoColumnWidth } action: { twoColumn in
            if isTwoColumn != twoColumn { isTwoColumn = twoColumn }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(LocalizedString.string("pulse.title"))
    }

    @ViewBuilder
    private func columns(_ snapshot: PulseSnapshot, now: Date) -> some View {
        let left = !snapshot.waiting.isEmpty || !snapshot.aboutYou.isEmpty
        let right = !snapshot.voice.isEmpty
        if left || right {
            let layout = isTwoColumn && left && right
                ? AnyLayout(HStackLayout(alignment: .top, spacing: PulseMetrics.gutter))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: PulseMetrics.gutter))
            layout {
                if left {
                    VStack(alignment: .leading, spacing: PulseMetrics.gutter) {
                        if !snapshot.waiting.isEmpty { PulseWaitingSection(items: snapshot.waiting, now: now) }
                        if !snapshot.aboutYou.isEmpty { PulseAboutYouSection(items: snapshot.aboutYou, now: now) }
                    }
                    .frame(maxWidth: .infinity, alignment: .top)
                    .layoutPriority(1)
                }
                if right {
                    PulseVoiceSection(rooms: snapshot.voice)
                        .frame(maxWidth: left && isTwoColumn ? 340 : .infinity, alignment: .top)
                }
            }
        }
    }
}

// MARK: - Hero

private struct PulseHero: View {
    @Environment(AppModel.self) private var model
    var snapshot: PulseSnapshot
    var now: Date
    @State private var editingNicknames = false

    var body: some View {
        HStack(alignment: .center, spacing: 24) {
            VStack(alignment: .leading, spacing: 8) {
                Text(greeting)
                    .font(.system(size: 30, weight: .semibold, design: .default))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(snapshot.summary)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .contentTransition(.numericText())
                HStack(spacing: 10) {
                    if model.pulse.isYoung {
                        Label(LocalizedString.string("pulse.collecting", model.pulse.startedAt.formatted(date: .abbreviated, time: .omitted)),
                              systemImage: "lock")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    } else {
                        Label(LocalizedString.string("pulse.localOnly"), systemImage: "lock")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    Button { editingNicknames = true } label: {
                        Image(systemName: "person.text.rectangle").font(.caption)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tertiary)
                    .help(LocalizedString.string("pulse.nicknames.title"))
                    .accessibilityLabel(LocalizedString.string("pulse.nicknames.title"))
                    .popover(isPresented: $editingNicknames, arrowEdge: .bottom) { PulseNicknamesEditor() }
                }
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
            PulseEmblem(calm: snapshot.isCalm)
        }
        .accessibilityElement(children: .contain)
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

/// The PaneCord mark as one sculptural piece of Liquid Glass, with a slow ambient glow that
/// stays still under Reduce Motion and turns solid under Reduce Transparency.
private struct PulseEmblem: View {
    var calm: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.backgroundStylePreference) private var backgroundStyle
    @State private var breathing = false

    var body: some View {
        let size: CGFloat = calm ? 132 : 96
        ZStack {
            Circle()
                .fill(.primary.opacity(0.07))
                .frame(width: size * 1.1, height: size * 1.1)
                .blur(radius: size * 0.28)
                .scaleEffect(breathing ? 1.08 : 0.94)
                .opacity(breathing ? 1 : 0.6)
            if reduceTransparency || backgroundStyle == .opaque {
                PaneCordGlyph().fill(.secondary).frame(width: size, height: size * 0.9)
            } else {
                Color.clear
                    .frame(width: size, height: size * 0.9)
                    .glassEffect(.regular, in: PaneCordGlyph())
            }
        }
        .frame(width: size * 1.3, height: size * 1.2)
        .accessibilityHidden(true)
        .onAppear { startBreathing() }
        .onChange(of: reduceMotion) { startBreathing() }
    }

    private func startBreathing() {
        guard !reduceMotion else { breathing = false; return }
        withAnimation(.easeInOut(duration: 4.5).repeatForever(autoreverses: true)) { breathing = true }
    }
}
