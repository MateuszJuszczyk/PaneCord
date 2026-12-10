import Accessibility
import Observation
import SwiftUI

/// A short-lived message for something that happened on its own: a download finished, a
/// switch failed, the connection dropped. It never blocks and never takes focus.
public struct Toast: Identifiable, Equatable {
    public enum Kind: Equatable, Sendable { case info, success, error }

    public let id = UUID()
    public let kind: Kind
    public let message: String
    public let actionTitle: String?
    let action: (@MainActor () -> Void)?

    public static func == (lhs: Toast, rhs: Toast) -> Bool { lhs.id == rhs.id }
}

/// Shows toasts a few at a time. A burst waits in a queue instead of stacking without bound,
/// and the same message is never on screen twice.
@MainActor @Observable
public final class ToastCenter {
    public static let shared = ToastCenter()
    public static let visibleLimit = 3

    public private(set) var visible: [Toast] = []
    @ObservationIgnored private var queue: [Toast] = []
    @ObservationIgnored private var timers: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private let lifetime: @Sendable (Toast.Kind) -> Duration

    public init(lifetime: @escaping @Sendable (Toast.Kind) -> Duration = { $0 == .error ? .seconds(7) : .seconds(4) }) {
        self.lifetime = lifetime
    }

    public func show(_ message: String, kind: Toast.Kind = .info, actionTitle: String? = nil,
                     action: (@MainActor () -> Void)? = nil) {
        guard !message.isEmpty,
              !visible.contains(where: { $0.message == message }),
              !queue.contains(where: { $0.message == message }) else { return }
        let toast = Toast(kind: kind, message: message, actionTitle: actionTitle, action: action)
        if visible.count < Self.visibleLimit { present(toast) } else { queue.append(toast) }
    }

    public func dismiss(_ id: Toast.ID) {
        timers.removeValue(forKey: id)?.cancel()
        guard let index = visible.firstIndex(where: { $0.id == id }) else {
            queue.removeAll { $0.id == id }
            return
        }
        visible.remove(at: index)
        if !queue.isEmpty { present(queue.removeFirst()) }
    }

    public func perform(_ toast: Toast) {
        toast.action?()
        dismiss(toast.id)
    }

    private func present(_ toast: Toast) {
        visible.append(toast)
        let wait = lifetime(toast.kind)
        timers[toast.id] = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            self?.dismiss(toast.id)
        }
    }
}

/// The toast stack, pinned to the bottom of the window. Toasts slide up and fade; with Reduce
/// Motion they only fade.
public struct ToastStack: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var center = ToastCenter.shared

    public init() {}

    public var body: some View {
        VStack(spacing: 8) {
            ForEach(center.visible) { toast in
                ToastRow(toast: toast, center: center)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .center)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.3, bounce: 0), value: center.visible.map(\.id))
        .allowsHitTesting(!center.visible.isEmpty)
    }
}

private struct ToastRow: View {
    let toast: Toast
    let center: ToastCenter

    private var symbol: String {
        switch toast.kind {
        case .info: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        case .error: "exclamationmark.triangle.fill"
        }
    }
    private var tint: Color {
        switch toast.kind {
        case .info: .secondary
        case .success: .green
        case .error: .orange
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint).accessibilityHidden(true)
            Text(toast.message).font(.callout).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            if let title = toast.actionTitle {
                Button(title) { center.perform(toast) }.buttonStyle(.link)
            }
            Button { center.dismiss(toast.id) } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityLabel(LocalizedString.string("common.dismiss"))
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: 440)
        .background(.regularMaterial, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
        .accessibilityElement(children: .combine)
        .onAppear { AccessibilityNotification.Announcement(toast.message).post() }
    }
}
