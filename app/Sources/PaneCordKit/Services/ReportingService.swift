import Foundation
import PaneCordCore

/// Reporting a user or a message to Discord Trust & Safety. The questionnaire menu is
/// Discord's current flow (`GET /reporting/menu/{type}` walked node by node, then
/// `POST /reporting/{type}`); the reasons calls are the older fallback used when the
/// menu cannot be loaded.
public protocol ReportingService: Sendable {
    /// The questionnaire for one report type.
    func reportMenu(_ kind: ReportTargetKind) async throws -> ReportMenu
    /// Submits a walked questionnaire and returns Discord's report id.
    func submitReport(_ submission: ReportSubmission) async throws -> String
    /// The older reasons list for one target.
    func reportReasons(target: ReportTarget) async throws -> [ReportReason]
    /// Creates a report by older-API reason id and returns Discord's report id.
    func createReport(target: ReportTarget, reason: Int64) async throws -> String
}

extension ReportingService {
    public func reportMenu(_ kind: ReportTargetKind) async throws -> ReportMenu { throw MessageSearchError.notImplemented }
    public func submitReport(_ submission: ReportSubmission) async throws -> String { throw MessageSearchError.notImplemented }
    public func reportReasons(target: ReportTarget) async throws -> [ReportReason] { throw MessageSearchError.notImplemented }
    public func createReport(target: ReportTarget, reason: Int64) async throws -> String { throw MessageSearchError.notImplemented }
}

extension CoreDiscordClient {
    public func reportMenu(_ kind: ReportTargetKind) async throws -> ReportMenu {
        Self.reportMenu(try await client.reportMenu(kind: kind.wireName))
    }

    public func submitReport(_ submission: ReportSubmission) async throws -> String {
        try await client.submitReport(submission: submission.wire)
    }

    public func reportReasons(target: ReportTarget) async throws -> [ReportReason] {
        try await client.reportReasons(target: target.wire).map(Self.reportReason)
    }

    public func createReport(target: ReportTarget, reason: Int64) async throws -> String {
        try await client.createReportWithReason(target: target.wire, reason: reason)
    }

    nonisolated static func reportMenu(_ value: ReportMenuView) -> ReportMenu {
        var nodes: [Int64: ReportNode] = [:]
        for entry in value.nodes {
            nodes[entry.id] = reportNode(entry.node)
        }
        return ReportMenu(name: value.name, variant: value.variant, version: value.version,
                          language: value.language, rootNodeID: value.rootNodeId,
                          successNodeID: value.successNodeId, failNodeID: value.failNodeId,
                          nodes: nodes)
    }

    nonisolated static func reportNode(_ value: ReportNodeView) -> ReportNode {
        ReportNode(id: value.id, key: value.key, header: value.header,
                   subheader: value.subheader, info: value.info, reportType: value.reportType,
                   children: value.children.map {
                       ReportChild(name: $0.name, targetNodeID: $0.targetNodeId)
                   },
                   elements: value.elements.map(reportElement),
                   buttonType: value.buttonType, buttonTarget: value.buttonTarget,
                   isAutoSubmit: value.isAutoSubmit,
                   isMultiSelectRequired: value.isMultiSelectRequired)
    }

    nonisolated static func reportElement(_ value: ReportElementView) -> ReportElement {
        ReportElement(name: value.name, kind: value.kind,
                      shouldSubmitData: value.shouldSubmitData,
                      checkboxOptions: value.checkboxOptions,
                      dropdownTitle: value.dropdownTitle,
                      dropdownOptions: value.dropdownOptions.map {
                          ReportDropdownOption(value: $0.value, label: $0.label)
                      },
                      freeTextTitle: value.freeTextTitle,
                      freeTextSubtitle: value.freeTextSubtitle,
                      freeTextPlaceholder: value.freeTextPlaceholder,
                      freeTextRows: value.freeTextRows,
                      freeTextCharacterLimit: value.freeTextCharacterLimit,
                      freeTextPattern: value.freeTextPattern,
                      textHeader: value.textHeader, textBody: value.textBody)
    }

    nonisolated static func reportReason(_ value: ReportReasonView) -> ReportReason {
        ReportReason(reason: value.reason, label: value.label, descriptionText: value.description)
    }
}

extension ReportTarget {
    var wire: ReportTargetView {
        ReportTargetView(userId: userID, channelId: channelID, messageId: messageID,
                         guildId: guildID)
    }
}

extension ReportSubmission {
    var wire: ReportSubmissionView {
        ReportSubmissionView(kind: kind.wireName, target: target.wire, version: version,
                             variant: variant, language: language, breadcrumbs: breadcrumbs,
                             elements: elements.map {
                                 ReportElementValueView(name: $0.name, value: $0.value, rows: $0.rows)
                             })
    }
}
