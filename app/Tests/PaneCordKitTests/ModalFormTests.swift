import Foundation
import Testing
@testable import PaneCordKit

private func form(_ inputs: [ModalInput] = [ModalInput(customID: "reason", label: "Reason")]) -> ModalForm {
    ModalForm(applicationID: 100, channel: 10, guild: 9, title: "Report",
              customID: "report", inputs: inputs)
}

@Suite struct ModalFormParseTests {
    @Test func aTextInputCarriesItsBoundsAndStyle() {
        let payload: [String: Any] = [
            "custom_id": "report",
            "title": "Report",
            "components": [[
                "type": 1,
                "components": [[
                    "type": 4, "custom_id": "detail", "label": "Detail", "style": 2,
                    "required": false, "min_length": 3, "max_length": 500,
                    "placeholder": "Say more", "value": "prefilled",
                ]],
            ]],
        ]
        let form = ModalForm.parse(payload, application: 100, channel: 10, guild: nil)
        #expect(form?.inputs.count == 1)
        let input = form?.inputs.first
        #expect(input?.customID == "detail")
        #expect(input?.label == "Detail")
        #expect(input?.style == .paragraph)
        #expect(input?.required == false)
        #expect(input?.minLength == 3)
        #expect(input?.maxLength == 500)
        #expect(input?.placeholder == "Say more")
        #expect(input?.value == "prefilled")
        #expect(form?.guild == nil)
    }

    @Test func aPayloadWithoutACustomIdOrAnInputHasNothingToRender() {
        #expect(ModalForm.parse(nil, application: 1, channel: 2, guild: nil) == nil)
        #expect(ModalForm.parse(["title": "x"], application: 1, channel: 2, guild: nil) == nil)
        #expect(ModalForm.parse(["custom_id": ""], application: 1, channel: 2, guild: nil) == nil)
        #expect(ModalForm.parse(["custom_id": "x", "components": []], application: 1, channel: 2, guild: nil) == nil)
    }

    @Test func aMalformedInputIsDroppedOnItsOwn() {
        let payload: [String: Any] = [
            "custom_id": "report",
            "components": [
                ["type": 1, "components": [
                    ["type": 4, "custom_id": "good", "label": "Good"],
                    ["type": 4, "label": "No id"],
                    ["type": 4, "custom_id": "noLabel"],
                    ["type": 2, "custom_id": "notATextInput", "label": "Button"],
                ]],
                ["type": 2, "components": [["type": 4, "custom_id": "wrongRow", "label": "x"]]],
            ],
        ]
        let form = ModalForm.parse(payload, application: 1, channel: 2, guild: nil)
        #expect(form?.inputs.map(\.customID) == ["good"])
    }

    @Test func theInputCountIsCappedAtDiscordsCeiling() {
        let children = (0..<8).map { ["type": 4, "custom_id": "f\($0)", "label": "F\($0)"] as [String: Any] }
        let payload: [String: Any] = ["custom_id": "x", "components": [["type": 1, "components": children]]]
        #expect(ModalForm.parse(payload, application: 1, channel: 2, guild: nil)?.inputs.count
                == ModalForm.maximumInputs)
    }

    @Test func aLengthBoundIsClampedToDiscordsCeiling() {
        let payload: [String: Any] = [
            "custom_id": "x",
            "components": [["type": 1, "components": [
                ["type": 4, "custom_id": "a", "label": "A", "max_length": 99_999, "min_length": 99_999],
            ]]],
        ]
        let input = ModalForm.parse(payload, application: 1, channel: 2, guild: nil)?.inputs.first
        #expect(input?.maxLength == ModalInput.maximumLength)
        #expect(input?.minLength == ModalInput.maximumLength, "the minimum cannot exceed the maximum")
    }

    @Test func aRepeatedInputIdInOneRowRejectsTheForm() {
        let payload: [String: Any] = [
            "custom_id": "report",
            "components": [["type": 1, "components": [
                ["type": 4, "custom_id": "detail", "label": "Detail"],
                ["type": 4, "custom_id": "detail", "label": "Detail again"],
            ]]],
        ]
        #expect(ModalForm.parse(payload, application: 1, channel: 2, guild: nil) == nil)
    }

    @Test func aRepeatedInputIdAcrossRowsRejectsTheForm() {
        let payload: [String: Any] = [
            "custom_id": "report",
            "components": [
                ["type": 1, "components": [["type": 4, "custom_id": "detail", "label": "Detail"]]],
                ["type": 1, "components": [["type": 4, "custom_id": "detail", "label": "Detail"]]],
            ],
        ]
        #expect(ModalForm.parse(payload, application: 1, channel: 2, guild: nil) == nil)
    }

    @Test func distinctInputsKeepTheirOrder() {
        let payload: [String: Any] = [
            "custom_id": "report",
            "components": [
                ["type": 1, "components": [["type": 4, "custom_id": "b", "label": "B"]]],
                ["type": 1, "components": [["type": 4, "custom_id": "a", "label": "A"]]],
            ],
        ]
        #expect(ModalForm.parse(payload, application: 1, channel: 2, guild: nil)?.inputs.map(\.customID) == ["b", "a"])
    }

    @Test func anUntitledFormFallsBackToACataloguedTitle() {
        let untitled = ModalForm(applicationID: 1, channel: 2, title: "", customID: "x",
                                 inputs: [ModalInput(customID: "a", label: "A")])
        #expect(untitled.displayTitle == LocalizedString.string("chat.modal.untitled"))
        #expect(form().displayTitle == "Report")
    }
}

@Suite struct ModalFormValidationTests {
    @Test func aRequiredInputMustCarryText() {
        let failure = form().validationFailure(["reason": "   "])
        #expect(failure == .required("Reason"))
        #expect(failure?.message == LocalizedString.string("chat.modal.required", "Reason"))
        #expect(form().validationFailure(["reason": "spam"]) == nil)
    }

    @Test func anOptionalInputMayStayEmpty() {
        let optional = form([ModalInput(customID: "note", label: "Note", required: false)])
        #expect(optional.validationFailure(["note": ""]) == nil)
    }

    @Test func aValueOverTheCeilingIsRejected() {
        let bounded = form([ModalInput(customID: "reason", label: "Reason", maxLength: 4)])
        #expect(bounded.validationFailure(["reason": "abcde"]) == .tooLong("Reason", 4))
        #expect(bounded.validationFailure(["reason": "abcd"]) == nil)
    }

    @Test func aValueUnderTheFloorIsRejected() {
        let bounded = form([ModalInput(customID: "reason", label: "Reason", minLength: 3)])
        #expect(bounded.validationFailure(["reason": "ab"]) == .tooShort("Reason", 3))
        #expect(bounded.validationFailure(["reason": "abc"]) == nil)
    }

    @Test func anAbsentValueFallsBackToThePayloadsOwn() {
        let prefilled = form([ModalInput(customID: "reason", label: "Reason", value: "spam")])
        #expect(prefilled.validationFailure([:]) == nil)
        #expect(prefilled.submission([:]) == [ModalInputValue(customID: "reason", value: "spam")])
    }

    @Test func theSubmissionKeepsTheFormsOrder() {
        let two = form([ModalInput(customID: "a", label: "A"), ModalInput(customID: "b", label: "B")])
        #expect(two.submission(["b": "second", "a": "first"])
                == [ModalInputValue(customID: "a", value: "first"),
                    ModalInputValue(customID: "b", value: "second")])
    }
}

/// Records what the model submitted, so a test can tell a rejected form from a sent one.
private final class ModalRecorder: @unchecked Sendable {
    var submitted: (form: ModalForm, values: [ModalInputValue])?
    var failSubmit = false
}

/// Opens a fixed modal form on invocation and records the submit that follows.
private struct ModalService: DiscordClientService {
    let recorder: ModalRecorder
    var body: String
    func currentUser() async throws -> User { User(id: 1, username: "fixed", displayName: "Fixed", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        throw DiscordServiceError.sendFailed("no transport")
    }
    func invokeApplicationCommand(_ command: ApplicationCommand, guild: Snowflake?, channel: Snowflake,
                                  options: [CommandOptionValue]) async throws -> String { body }
    func submitModal(_ form: ModalForm, values: [ModalInputValue]) async throws -> String {
        if recorder.failSubmit { throw DiscordServiceError.sendFailed("interactions unavailable") }
        recorder.submitted = (form, values)
        return #"{"type":4,"data":{"content":"submitted","flags":64}}"#
    }
}

private let modalCommand = ApplicationCommand(
    id: 3, applicationID: 100, name: "report", description: "Report a message")

private let modalBody = #"{"type":9,"data":{"custom_id":"report","title":"Report","components":[{"type":1,"components":[{"type":4,"custom_id":"reason","label":"Reason"}]}]}}"#

@MainActor @Suite struct ModalSubmitModelTests {
    private func model(failSubmit: Bool = false) -> (AppModel, ModalRecorder) {
        let recorder = ModalRecorder()
        recorder.failSubmit = failSubmit
        let model = AppModel(service: ModalService(recorder: recorder, body: modalBody),
                             persistsAppearance: false)
        return (model, recorder)
    }

    private func open(_ model: AppModel) async {
        _ = await model.invokeApplicationCommand(modalCommand, guild: nil, channel: 10, options: [])
    }

    @Test func duplicateModalFieldsProduceANoticeInsteadOfASheet() async {
        let field = #"{"type":4,"custom_id":"reason","label":"Reason"}"#
        let body = modalBody.replacingOccurrences(of: field, with: field + "," + field)
        let model = AppModel(service: ModalService(recorder: ModalRecorder(), body: body),
                             persistsAppearance: false, persistsDrafts: false)
        await open(model)
        #expect(model.modalForm == nil)
        #expect(model.interactionNotice?.channel == 10)
        #expect(model.interactionNotice?.text.isEmpty == false)
    }

    @Test func aValidSubmitReachesTheServiceAndClosesTheForm() async {
        let (model, recorder) = model()
        await open(model)
        await model.submitModal(["reason": "spam"])
        #expect(model.modalForm == nil)
        #expect(model.commandError == nil)
        #expect(recorder.submitted?.form.customID == "report")
        #expect(recorder.submitted?.values == [ModalInputValue(customID: "reason", value: "spam")])
    }

    @Test func anInvalidSubmitNeverReachesTheService() async {
        let (model, recorder) = model()
        await open(model)
        await model.submitModal(["reason": ""])
        #expect(model.modalForm != nil, "the form stays open")
        #expect(model.commandError == LocalizedString.string("chat.modal.required", "Reason"))
        #expect(recorder.submitted == nil)
    }

    @Test func aFailedSubmitKeepsTheFormOpen() async {
        let (model, recorder) = model(failSubmit: true)
        await open(model)
        await model.submitModal(["reason": "spam"])
        #expect(model.modalForm != nil)
        #expect(model.commandError != nil)
        #expect(recorder.submitted == nil)
    }

    @Test func aSubmitWithNoOpenFormDoesNothing() async {
        let (model, recorder) = model()
        await model.submitModal(["reason": "spam"])
        #expect(recorder.submitted == nil)
        #expect(model.commandError == nil)
    }

    @Test func theAnswerToASubmitBecomesANotice() async {
        let (model, _) = model()
        await open(model)
        await model.submitModal(["reason": "spam"])
        #expect(model.interactionNotice?.text == "submitted")
        #expect(model.interactionNotice?.ephemeral == true)
    }

    @Test func aSlowAnswerDoesNotCloseAReopenedIdenticalForm() async {
        // The second form is value-identical to the first, so only the presentation
        // token can tell the late answer apart from the new sheet's own result.
        let recorder = ModalRecorder()
        let gated = ModalGateService(recorder: recorder, body: modalBody)
        let model = AppModel(service: gated, persistsAppearance: false)
        await open(model)
        let first = Task { await model.submitModal(["reason": "spam"]) }
        await gated.waitForSubmit()
        model.dismissModal()
        await open(model)
        let reopened = model.modalForm
        #expect(reopened != nil)
        await gated.releaseSubmit()
        await first.value
        #expect(model.modalForm == reopened, "the stale answer must not close the new form")
        #expect(model.commandError == nil, "the stale answer must not overwrite the new form's state")
    }
}

/// Holds a modal submit until the test lets it through.
private actor ModalGateService: DiscordClientService {
    let recorder: ModalRecorder
    var body: String
    private var waiter: CheckedContinuation<Void, Never>?
    private var entered: CheckedContinuation<Void, Never>?
    init(recorder: ModalRecorder, body: String) { self.recorder = recorder; self.body = body }
    func waitForSubmit() async {
        if waiter != nil { return }
        await withCheckedContinuation { entered = $0 }
    }
    func releaseSubmit() { waiter?.resume(); waiter = nil }
    func currentUser() async throws -> User { User(id: 1, username: "fixed", displayName: "Fixed", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        throw DiscordServiceError.sendFailed("no transport")
    }
    func invokeApplicationCommand(_ command: ApplicationCommand, guild: Snowflake?, channel: Snowflake,
                                  options: [CommandOptionValue]) async throws -> String { body }
    func submitModal(_ form: ModalForm, values: [ModalInputValue]) async throws -> String {
        recorder.submitted = (form, values)
        await withCheckedContinuation { waiter = $0; entered?.resume(); entered = nil }
        return #"{"type":4,"data":{"content":"submitted","flags":64}}"#
    }
}
