import Foundation

/// The reporting questionnaire and reasons the mock hands out, so the report sheet's
/// walk, submission and fallback are all observable without a live account.
extension MockDiscordClient {
    func mockSetReportMenuFailure(_ value: Bool) { failReportMenu = value }
    func mockSetReportSubmitFailure(_ value: Bool) { failReportSubmit = value }
    func mockSetReportReasonsFailure(_ value: Bool) { failReportReasons = value }

    public func reportMenu(_ kind: ReportTargetKind) async throws -> ReportMenu {
        try await delay()
        guard !failReportMenu else { throw DiscordServiceError.sendFailed("report menu unavailable") }
        reportedMenus.append(kind)
        let root = ReportNode(
            id: 1, key: "ROOT", header: "What's happening?",
            children: [ReportChild(name: "Harassment", targetNodeID: 2),
                       ReportChild(name: "Spam", targetNodeID: 3)],
            buttonType: "next")
        let summary = ReportNode(
            id: 2, key: "SUBMIT", header: "Report summary",
            subheader: "Review your report before submitting.",
            reportType: "harassment",
            elements: [ReportElement(name: "details", kind: "free_text",
                                     shouldSubmitData: true,
                                     freeTextTitle: "Details",
                                     freeTextPlaceholder: "Tell us what happened",
                                     freeTextRows: 3, freeTextCharacterLimit: 800)],
            buttonType: "submit")
        let automatic = ReportNode(
            id: 3, key: "AUTO", header: "Report summary", reportType: "spam",
            elements: [], buttonType: "submit", isAutoSubmit: true)
        let success = ReportNode(
            id: 9, key: "SUCCESS", header: "Report submitted",
            subheader: "Thanks for helping make Discord safer.",
            buttonType: "done")
        return ReportMenu(name: kind.wireName, variant: "fixture", version: "1.0",
                          language: "en", rootNodeID: 1, successNodeID: 9,
                          nodes: [1: root, 2: summary, 3: automatic, 9: success])
    }

    public func submitReport(_ submission: ReportSubmission) async throws -> String {
        try await delay()
        guard !failReportSubmit else { throw DiscordServiceError.sendFailed("report submission unavailable") }
        guard submission.target.isValid, !submission.breadcrumbs.isEmpty else {
            throw DiscordServiceError.unknownChannel
        }
        submittedReports.append(submission)
        return "424242"
    }

    public func reportReasons(target: ReportTarget) async throws -> [ReportReason] {
        try await delay()
        guard !failReportReasons, target.isValid else {
            throw DiscordServiceError.unknownChannel
        }
        return [
            ReportReason(reason: 1, label: "Harassment",
                         descriptionText: "Insults, threats, or unwanted attention."),
            ReportReason(reason: 2, label: "Spam or phishing links",
                         descriptionText: "Fake links, invites, or malicious attachments."),
            ReportReason(reason: 3, label: "Something else",
                         descriptionText: "None of the other reasons fit."),
        ]
    }

    public func createReport(target: ReportTarget, reason: Int64) async throws -> String {
        try await delay()
        guard !failReportSubmit, target.isValid, reason >= 0 else {
            throw DiscordServiceError.unknownChannel
        }
        createdReasonReports.append((target, reason))
        return "424243"
    }
}
