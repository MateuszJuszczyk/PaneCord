import SwiftUI

enum PulseMetrics {
    static let rowHeight: CGFloat = 44
    static let twoColumnWidth: CGFloat = 720
    static let gutter: CGFloat = 32
    static let icon: CGFloat = 32
    /// How far a row's highlight reaches past its text, so the text lines up with the headings.
    static let bleed: CGFloat = 10
}

/// The square before a row that has no face: a channel or a room.
struct PulseTile: View {
    var symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.callout.weight(.medium))
            .foregroundStyle(.secondary)
            .frame(width: PulseMetrics.icon, height: PulseMetrics.icon)
            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A quiet section heading: plain text, an optional count and an optional trailing note.
struct PulseSectionHeader: View {
    var title: String
    var count: Int?
    var note: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title).font(.headline)
            if let count { Text(count, format: .number).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary) }
            Spacer(minLength: 8)
            if let note { Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Compact relative time. Plain secondary text under a day; an amber pill once overdue.
struct PulseTimeLabel: View {
    var since: Date
    var now: Date
    var flagsOverdue = false

    var body: some View {
        let text = PulseStore.compactTime(since: since, now: now)
        if flagsOverdue, PulseStore.isOverdue(since: since, now: now) {
            Text(text)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(Color(nsColor: .systemOrange))
                .padding(.horizontal, 6)
                .frame(height: 18)
                .background(Color(nsColor: .systemOrange).opacity(0.14), in: Capsule())
                .accessibilityLabel(LocalizedString.string("pulse.a11y.overdue", text))
        } else {
            Text(text)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

/// The subtle LIVE badge for a screen share.
struct PulseLiveBadge: View {
    var body: some View {
        Text(LocalizedString.string("voice.live.badge"))
            .font(.system(size: 9, weight: .heavy))
            .foregroundStyle(Color(nsColor: .systemRed))
            .padding(.horizontal, 5)
            .frame(height: 15)
            .background(Color(nsColor: .systemRed).opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

/// A row that reveals its actions on hover and keeps the same actions in the context menu,
/// so nothing is permanently cluttered and nothing is hover-only.
struct PulseRow<Content: View, Trailing: View, Actions: View, Menu: View>: View {
    var action: () -> Void
    @ViewBuilder var content: () -> Content
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var actions: () -> Actions
    @ViewBuilder var menu: () -> Menu
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        action: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder trailing: @escaping () -> Trailing,
        @ViewBuilder actions: @escaping () -> Actions,
        @ViewBuilder menu: @escaping () -> Menu
    ) {
        self.action = action
        self.content = content
        self.trailing = trailing
        self.actions = actions
        self.menu = menu
    }

    init(
        action: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder actions: @escaping () -> Actions,
        @ViewBuilder menu: @escaping () -> Menu
    ) where Trailing == EmptyView {
        self.init(action: action, content: content, trailing: { EmptyView() }, actions: actions, menu: menu)
    }

    var body: some View {
        HStack(spacing: 8) {
            Button(action: action) {
                HStack(spacing: 12) { content() }
                    .frame(minHeight: PulseMetrics.rowHeight)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plainHand)
            // Over the row's own text, so the button after it stays where it is.
            .overlay(alignment: .trailing) {
                if Actions.self != EmptyView.self { hoverActions }
            }
            trailing()
        }
        .padding(.horizontal, PulseMetrics.bleed)
        .frame(minHeight: PulseMetrics.rowHeight)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.primary.opacity(hovering ? 0.06 : 0))
        }
        .contentShape(Rectangle())
        .contextMenu { menu() }
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
        .padding(.horizontal, -PulseMetrics.bleed)
    }

    private var hoverActions: some View {
        HStack(spacing: 2) { actions() }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(.regularMaterial, in: Capsule())
            .opacity(hovering ? 1 : 0)
            .allowsHitTesting(hovering)
            .accessibilityHidden(!hovering)
    }
}

/// A row's name with one quiet line under it.
struct PulseRowText: View {
    var title: String
    var subtitle: String
    var emphasized = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.body.weight(emphasized ? .bold : .medium)).lineLimit(1)
            if !subtitle.isEmpty { Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
        }
    }
}

/// A small icon-only hover action.
struct PulseHoverButton: View {
    var title: String
    var symbol: String
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.caption.weight(.semibold)).frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plainHand)
        .foregroundStyle(.secondary)
        .help(title)
        .accessibilityLabel(title)
    }
}

/// The Pulse entry above Friends in the DM sidebar.
struct PulseSidebarRow: View {
    @Environment(AppModel.self) private var model
    var height: CGFloat? = nil

    var body: some View {
        let rowHeight = height ?? DensityMetrics(model.appearance.density).sidebarRow
        let waiting = model.pulse.waiting(model.pulseWaitingCandidates).count
        let selected = model.showingPulse
        Button { Task { await model.selectPulse() } } label: {
            HStack(spacing: 8) {
                Image(systemName: "waveform.path.ecg")
                    .font(.body.weight(.medium))
                    .frame(width: 18)
                    .foregroundStyle(selected ? .primary : .secondary)
                Text(LocalizedString.string("pulse.title"))
                    .font(Typography.shared.style.label(.body.weight(selected ? .semibold : .regular),
                                                        size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if waiting > 0 {
                    Text(waiting, format: .number)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(LocalizedString.string("pulse.summary.waiting", waiting))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(SidebarRowChrome(selected: selected, height: rowHeight))
        }
        .buttonStyle(.plainHand)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Add and remove the extra names Pulse listens for.
struct PulseNicknamesEditor: View {
    @Environment(AppModel.self) private var model
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(LocalizedString.string("pulse.nicknames.title")).font(.headline)
            Text(LocalizedString.string("pulse.nicknames.explanation"))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField(LocalizedString.string("pulse.nicknames.placeholder"), text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                Button(LocalizedString.string("pulse.nicknames.add"), action: add)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).count < 2)
            }
            if !model.pulse.nicknames.isEmpty {
                FlowChips(names: model.pulse.nicknames) { model.pulse.removeNickname($0) }
            }
        }
        .padding(16)
        .frame(width: 320)
    }

    private func add() {
        model.pulse.addNickname(draft)
        draft = ""
    }
}

private struct FlowChips: View {
    var names: [String]
    var remove: (String) -> Void
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(names, id: \.self) { name in
                    HStack(spacing: 4) {
                        Text(name).font(.callout).lineLimit(1)
                        Button { remove(name) } label: { Image(systemName: "xmark").font(.caption2.weight(.bold)) }
                            .buttonStyle(.plainHand)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(LocalizedString.string("pulse.nicknames.remove", name))
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(.primary.opacity(0.07), in: Capsule())
                }
            }
        }
    }
}
