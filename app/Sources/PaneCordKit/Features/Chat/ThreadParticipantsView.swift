import SwiftUI

/// Who follows one thread. Discord only sends the list while it is asked for, so the view
/// asks on appearance, reads it as it arrives and stops asking when it closes.
struct ThreadParticipantsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let thread: Snowflake
    @State private var roster: ThreadRoster?
    @State private var gaveUp = false

    /// Waits between reads while nothing has arrived, then while the list is open.
    static let firstReads = 20
    static let firstInterval = Duration.milliseconds(250)
    static let followInterval = Duration.seconds(2)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LocalizedString.string("chat.threads.participants")).font(.headline)
            if let roster, !roster.isEmpty {
                Text(LocalizedString.string("threads.rosterCount", roster.displayCount))
                    .font(.caption).foregroundStyle(.secondary)
                List(roster.members) { member in
                    Text(name(of: member)).lineLimit(1)
                }
                .listStyle(.plain).scrollContentBackground(.hidden)
            } else {
                Group {
                    if roster != nil || gaveUp {
                        Text(LocalizedString.string(roster == nil ? "chat.threads.participantsUnavailable" : "chat.threads.participantsEmpty"))
                            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // A fixed size, so the popover does not resize when the list arrives.
        .padding(12).frame(width: 240, height: 280, alignment: .topLeading)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: roster?.members.isEmpty)
        .task(id: thread) { await follow() }
        .onDisappear { Task { await model.service.watchThreadRoster(nil) } }
    }

    func name(of member: ThreadMember) -> String {
        if let known = model.member(member.userID) { return known.displayName }
        return member.name ?? model.knownUser(member.userID)?.displayName
            ?? LocalizedString.string("chat.threads.unknownParticipant")
    }

    private func follow() async {
        await model.service.watchThreadRoster(thread)
        var reads = 0
        while !Task.isCancelled {
            if let value = await model.threadRoster(thread: thread), value != roster { roster = value }
            reads += 1
            if reads >= Self.firstReads { gaveUp = true }
            do { try await Task.sleep(for: reads < Self.firstReads && roster == nil ? Self.firstInterval : Self.followInterval) }
            catch { return }
        }
    }
}
