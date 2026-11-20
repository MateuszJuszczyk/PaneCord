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
            TextField("Question", text: $question)
            ForEach(answers.indices, id: \.self) { index in
                HStack {
                    TextField("Answer \(index + 1)", text: $answers[index])
                    if answers.count > 2 { Button { answers.remove(at: index) } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain).accessibilityLabel("Remove answer \(index + 1)") }
                }
            }
            Button("Add answer") { answers.append("") }.disabled(answers.count >= 10)
            Toggle("Allow multiple answers", isOn: $multiselect)
            Picker("Duration", selection: $duration) {
                Text("1 hour").tag(UInt32(1)); Text("4 hours").tag(UInt32(4)); Text("24 hours").tag(UInt32(24)); Text("3 days").tag(UInt32(72)); Text("1 week").tag(UInt32(168))
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack { Spacer(); Button("Cancel") { dismiss() }; Button("Create") {
                pending = true; error = nil
                Task { do { try await submit(PollDraft(question: question, answers: answers, duration: duration, multiselect: multiselect)); dismiss() } catch { self.error = ServiceErrorMessage.text(error) }; pending = false }
            }.disabled(!valid || pending) }
        }.padding(24).frame(width: 420).disabled(pending)
    }
}
