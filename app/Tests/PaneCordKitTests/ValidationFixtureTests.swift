import Foundation
import Testing
@testable import PaneCordKit

/// Runs the shared Swift/Rust validation fixture in `core/fixtures`. Adding a
/// case there exercises both validators; a rule neither side implements here
/// must fail loudly instead of being skipped.
@Suite struct ValidationFixtureTests {
    private struct Fixture: Decodable {
        struct Case: Decodable {
            let rule: String
            let input: String
            let valid: Bool
        }
        let cases: [Case]
    }

    private func loadCases() throws -> [Fixture.Case] {
        // #filePath is …/app/Tests/PaneCordKitTests/ValidationFixtureTests.swift.
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // PaneCordKitTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // app
            .deletingLastPathComponent() // repository root
        let url = root.appendingPathComponent("core/fixtures/validation-cases.json")
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url)).cases
    }

    private func isValid(rule: String, input: String) -> Bool? {
        switch rule {
        case "soundboard_name":
            return SoundboardSound.validationFailure(name: input) == nil
        case "sticker_name":
            return (try? StickerDraft.validate(name: input, tags: "🔥")) != nil
        case "sticker_tags":
            return (try? StickerDraft.validate(name: "ab", tags: input)) != nil
        case "welcome_description":
            return WelcomeScreen(guildID: 1, description: input).validationFailure == nil
        case "welcome_channel_description":
            let screen = WelcomeScreen(guildID: 1,
                                       channels: [WelcomeChannel(channelID: 1, description: input)])
            return screen.validationFailure == nil
        case "screening_label":
            let form = MembershipScreening(guildID: 1, fields: [
                ScreeningField(kind: .textInput, label: input),
            ])
            return form.validationFailure == nil
        case "screening_description":
            let form = MembershipScreening(guildID: 1, description: input, fields: [
                ScreeningField(kind: .textInput, label: "Name"),
            ])
            return form.validationFailure == nil
        case "screening_placeholder":
            let form = MembershipScreening(guildID: 1, fields: [
                ScreeningField(kind: .textInput, label: "Name", placeholder: input),
            ])
            return form.validationFailure == nil
        case "screening_choice":
            let form = MembershipScreening(guildID: 1, fields: [
                ScreeningField(kind: .textInput, label: "Name", choices: [input]),
            ])
            return form.validationFailure == nil
        case "screening_answer_label":
            let submission = ScreeningSubmission(version: 1, answers: [
                ScreeningAnswer(label: input, value: "ok"),
            ])
            return submission.validationFailure == nil
        case "screening_answer_value":
            let submission = ScreeningSubmission(version: 1, answers: [
                ScreeningAnswer(label: "Name", value: input),
            ])
            return submission.validationFailure == nil
        default:
            return nil
        }
    }

    @Test func sharedValidationFixtureMatchesSwiftValidators() throws {
        let cases = try loadCases()
        #expect(!cases.isEmpty)
        for entry in cases {
            let actual = isValid(rule: entry.rule, input: entry.input)
            #expect(actual != nil, "unknown validation rule \(entry.rule)")
            #expect(actual == entry.valid,
                    "\(entry.rule) disagrees for input of \(entry.input.count) graphemes: \(String(entry.input.prefix(20)))")
        }
    }
}
