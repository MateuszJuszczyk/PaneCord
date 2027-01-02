import SwiftUI

struct PollComposerView: View {
    let submit: @MainActor (PollDraft) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var question = ""
    @State private var answers = ["", ""]
    @State private var duration: UInt32 = 24
    @State private var multiselect = false
    @State private var pending = false
    @State private var error: String?
    private var valid: Bool {
        !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && question.count <= 300 && (2...10).contains(answers.count) && answers.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.count <= 55 }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(LocalizedString.string("chat.poll.create")).font(.title2.bold())
            TextField(LocalizedString.string("chat.poll.question"), text: $question)
            ForEach(answers.indices, id: \.self) { index in
                HStack {
                    TextField(LocalizedString.string("chat.poll.answer", index + 1), text: $answers[index])
                    if answers.count > 2 { Button { answers.remove(at: index) } label: { Image(systemName: "minus.circle") }.buttonStyle(.plainHand).accessibilityLabel(LocalizedString.string("chat.poll.removeAnswer", index + 1)) }
                }
            }
            Button(LocalizedString.string("chat.poll.addAnswer")) { answers.append("") }.disabled(answers.count >= 10)
            Toggle(LocalizedString.string("chat.poll.multiple"), isOn: $multiselect)
            Picker(LocalizedString.string("chat.poll.duration"), selection: $duration) {
                ForEach([UInt32(1), 4, 24], id: \.self) { Text(Duration.seconds(Int($0) * 3_600).localized(in: .hours)).tag($0) }
                Text(Duration.seconds(3 * 86_400).localized(in: .days)).tag(UInt32(72))
                Text(Duration.seconds(7 * 86_400).localized(in: .weeks)).tag(UInt32(168))
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack { Spacer(); Button(LocalizedString.string("common.cancel")) { dismiss() }; Button(LocalizedString.string("common.create")) {
                pending = true; error = nil
                Task { do { try await submit(PollDraft(question: question, answers: answers, duration: duration, multiselect: multiselect)); dismiss() } catch { self.error = ServiceErrorMessage.text(error) }; pending = false }
            }.disabled(!valid || pending) }
        }.padding(24).frame(width: 420).disabled(pending)
    }
}
