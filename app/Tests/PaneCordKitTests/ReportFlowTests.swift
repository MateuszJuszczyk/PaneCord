import Foundation
import Testing
@testable import PaneCordKit

/// The reporting questionnaire walked against the mock transport: node navigation,
/// element answers, submission, auto-submit, and the reasons fallback when no menu
/// can be loaded.
@MainActor @Suite struct ReportFlowTests {
    @Test func walkingToASubmitNodePostsTheBreadcrumbsAndAnswers() async throws {
        let mock = MockDiscordClient()
        let flow = ReportFlow(target: .user(7), service: mock)
        await flow.start()
        #expect(flow.phase == .menu)
        #expect(flow.currentNodeID == 1)
        #expect(flow.breadcrumbs == [1])
        #expect(await mock.reportedMenus == [.user])

        guard let harassment = flow.currentNode?.children.first(where: { $0.name == "Harassment" }) else {
            Issue.record("fixture menu has no Harassment child")
            return
        }
        await flow.choose(harassment)
        #expect(flow.currentNodeID == 2)
        #expect(flow.breadcrumbs == [1, 2])

        guard let details = flow.currentNode?.elements.first(where: { $0.name == "details" }) else {
            Issue.record("submit node has no details element")
            return
        }
        flow.setFreeText(details, value: "Repeated insults in chat")
        #expect(flow.canPressButton)
        await flow.submit()
        #expect(flow.phase == .success)
        #expect(flow.reportID == "424242")
        #expect(flow.successNode?.header == "Report submitted")

        #expect(await mock.submittedReports.count == 1)
        let submitted = try #require(await mock.submittedReports.first)
        #expect(submitted.kind == .user)
        #expect(submitted.target.userID == 7)
        #expect(submitted.breadcrumbs == [1, 2])
        #expect(submitted.variant == "fixture")
        #expect(submitted.elements == [ReportElementValue(name: "details",
                                                           value: "Repeated insults in chat")])
    }

    @Test func anAutoSubmitNodePostsOnArrival() async throws {
        let mock = MockDiscordClient()
        let flow = ReportFlow(target: .message(channel: 11, message: 12, guild: 13), service: mock)
        await flow.start()
        guard let spam = flow.currentNode?.children.first(where: { $0.name == "Spam" }) else {
            Issue.record("fixture menu has no Spam child")
            return
        }
        await flow.choose(spam)
        #expect(flow.phase == .success)
        #expect(await mock.submittedReports.first?.breadcrumbs == [1, 3])
        #expect(await mock.submittedReports.first?.target.channelID == 11)
        #expect(await mock.submittedReports.first?.target.messageID == 12)
        #expect(await mock.submittedReports.first?.target.guildID == 13)
    }

    @Test func aMissingMenuFallsBackToTheReasonsList() async throws {
        let mock = MockDiscordClient()
        await mock.mockSetReportMenuFailure(true)
        let flow = ReportFlow(target: .user(7), service: mock)
        await flow.start()
        #expect(flow.phase == .reasons)
        #expect(flow.reasons.map(\.label).contains("Harassment"))

        guard let reason = flow.reasons.first else { Issue.record("no reasons"); return }
        await flow.submit(reason: reason)
        #expect(flow.phase == .success)
        #expect(flow.reportID == "424243")
        #expect(await mock.createdReasonReports.first?.target.userID == 7)
        #expect(await mock.createdReasonReports.first?.reason == reason.reason)
        #expect(await mock.submittedReports.isEmpty)
    }

    @Test func aMissingMenuAndMissingReasonsFailVisibly() async {
        let mock = MockDiscordClient()
        await mock.mockSetReportMenuFailure(true)
        await mock.mockSetReportReasonsFailure(true)
        let flow = ReportFlow(target: .user(7), service: mock)
        await flow.start()
        if case .failed = flow.phase {} else { Issue.record("expected the failed phase, got \(flow.phase)") }
        #expect(flow.errorMessage != nil)
    }

    @Test func aFailedSubmissionKeepsTheAnswersForARetry() async throws {
        let mock = MockDiscordClient()
        await mock.mockSetReportSubmitFailure(true)
        let flow = ReportFlow(target: .user(7), service: mock)
        await flow.start()
        guard let harassment = flow.currentNode?.children.first else {
            Issue.record("fixture menu has no children")
            return
        }
        await flow.choose(harassment)
        guard let details = flow.currentNode?.elements.first else {
            Issue.record("submit node has no elements")
            return
        }
        flow.setFreeText(details, value: "please retry")
        await flow.submit()
        #expect(flow.phase == .menu)
        #expect(flow.errorMessage != nil)
        #expect(flow.freeText(details) == "please retry")

        await mock.mockSetReportSubmitFailure(false)
        await flow.submit()
        #expect(flow.phase == .success)
        #expect(await mock.submittedReports.first?.elements.first?.value == "please retry")
    }

    @Test func freeTextIsBoundedByTheElementsLimit() async throws {
        let mock = MockDiscordClient()
        let flow = ReportFlow(target: .user(7), service: mock)
        await flow.start()
        guard let harassment = flow.currentNode?.children.first else {
            Issue.record("fixture menu shape changed")
            return
        }
        await flow.choose(harassment)
        guard let freeText = flow.currentNode?.elements.first(where: { $0.name == "details" }) else {
            Issue.record("no details element")
            return
        }
        flow.setFreeText(freeText, value: String(repeating: "x", count: 900))
        #expect(flow.freeText(freeText).count == 800)
    }

    @Test func targetsValidateTheirShape() {
        #expect(ReportTarget.user(7).isValid)
        #expect(!ReportTarget.user(0).isValid)
        #expect(ReportTarget.message(channel: 1, message: 2, guild: nil).isValid)
        #expect(!ReportTarget(kind: .user, userID: 7, channelID: 1).isValid)
        #expect(!ReportTarget(kind: .message, channelID: 1).isValid)
    }
}
