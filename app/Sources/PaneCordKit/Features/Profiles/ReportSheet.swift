import Foundation
import Observation
import SwiftUI

/// Walks Discord's reporting questionnaire for one target and submits it.
///
/// The menu is Discord's own: nodes carry a header, child choices that lead onward,
/// input elements (checkboxes, dropdowns, free text), and a button. Choosing a child
/// appends its node to the breadcrumbs; a `submit` button (or an auto-submit node,
/// which Discord submits on arrival) posts the walked path. When the menu cannot be
/// loaded the flow falls back to the older reasons list, the same fallback the
/// documented V1 API exists for. Nothing is recorded locally: the answers live only
/// in this flow until Discord answers with a report id.
@MainActor @Observable
final class ReportFlow {
    enum Phase: Equatable {
        case loading
        case menu
        case reasons
        case success
        case failed(String)
    }

    let target: ReportTarget
    @ObservationIgnored private let service: any ReportingService

    private(set) var phase: Phase = .loading
    private(set) var menu: ReportMenu?
    private(set) var currentNodeID: Int64 = 0
    private(set) var breadcrumbs: [Int64] = []
    private(set) var reasons: [ReportReason] = []
    /// What went wrong on the current step, cleared by the next success.
    private(set) var errorMessage: String?
    private(set) var isSubmitting = false
    /// The report id Discord returned, kept for the confirmation state.
    private(set) var reportID: String?

    @ObservationIgnored private var checkboxSelections: [String: Set<String>] = [:]
    @ObservationIgnored private var dropdownSelections: [String: String] = [:]
    /// Free-text answers by element name; reads and writes go through the helpers so
    /// the sheet's bindings stay in one place.
    var freeTextValues: [String: String] = [:]

    init(target: ReportTarget, service: any ReportingService) {
        self.target = target
        self.service = service
    }

    var currentNode: ReportNode? { menu?.node(currentNodeID) }

    /// The node Discord shows after a successful submission, when the menu names one.
    var successNode: ReportNode? {
        guard let menu, let successNodeID = menu.successNodeID else { return nil }
        return menu.node(successNodeID)
    }

    func start() async {
        phase = .loading
        errorMessage = nil
        do {
            let loaded = try await service.reportMenu(target.kind)
            menu = loaded
            breadcrumbs = [loaded.rootNodeID]
            currentNodeID = loaded.rootNodeID
            checkboxSelections = [:]
            dropdownSelections = [:]
            freeTextValues = [:]
            phase = .menu
            if currentNode?.isAutoSubmit == true {
                await submit()
            }
        } catch {
            // The questionnaire is the documented current flow, but it is server-driven
            // and can change shape; the reasons list needs only a choice and an id.
            await loadReasons(after: error)
        }
    }

    private func loadReasons(after menuError: Error) async {
        do {
            reasons = try await service.reportReasons(target: target)
            phase = .reasons
            errorMessage = nil
        } catch {
            phase = .failed(ServiceErrorMessage.text(error))
            errorMessage = ServiceErrorMessage.text(menuError)
        }
    }

    /// Follows one child choice to its node.
    func choose(_ child: ReportChild) async {
        guard let menu, menu.node(child.targetNodeID) != nil else { return }
        breadcrumbs.append(child.targetNodeID)
        currentNodeID = child.targetNodeID
        errorMessage = nil
        if currentNode?.isAutoSubmit == true {
            await submit()
        }
    }

    /// Presses the node's own button: `next` follows its target, `submit` posts.
    func pressButton() async {
        guard let node = currentNode else { return }
        switch node.buttonType {
        case "submit":
            await submit()
        case "next":
            guard let target = node.buttonTarget, menu?.node(target) != nil else { return }
            breadcrumbs.append(target)
            currentNodeID = target
            errorMessage = nil
            if currentNode?.isAutoSubmit == true {
                await submit()
            }
        default:
            break
        }
    }

    func submit() async {
        guard let menu, !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        let submission = ReportSubmission(
            kind: target.kind, target: target, version: menu.version,
            variant: menu.variant, language: menu.language,
            breadcrumbs: breadcrumbs, elements: elementValues())
        do {
            reportID = try await service.submitReport(submission)
            errorMessage = nil
            phase = .success
        } catch {
            // Stay on the node so the answers survive a retry.
            errorMessage = ServiceErrorMessage.text(error)
            if phase != .menu { phase = .menu }
        }
    }

    /// The fallback path: one reasons-list choice creates the report.
    func submit(reason: ReportReason) async {
        guard !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            reportID = try await service.createReport(target: target, reason: reason.reason)
            errorMessage = nil
            phase = .success
        } catch {
            errorMessage = ServiceErrorMessage.text(error)
        }
    }

    // MARK: Element answers

    func isChecked(_ element: ReportElement, row: [String]) -> Bool {
        checkboxSelections[element.name]?.contains(row.first ?? "") == true
    }

    func toggleCheckbox(_ element: ReportElement, row: [String]) {
        let key = row.first ?? ""
        var selected = checkboxSelections[element.name] ?? []
        if selected.contains(key) {
            selected.remove(key)
        } else {
            selected.insert(key)
        }
        checkboxSelections[element.name] = selected
    }

    func dropdownSelection(_ element: ReportElement) -> String? {
        dropdownSelections[element.name]
    }

    func setDropdownSelection(_ element: ReportElement, value: String) {
        if value.isEmpty {
            dropdownSelections[element.name] = nil
        } else {
            dropdownSelections[element.name] = value
        }
    }

    func freeText(_ element: ReportElement) -> String {
        freeTextValues[element.name] ?? ""
    }

    func setFreeText(_ element: ReportElement, value: String) {
        let limit = element.freeTextCharacterLimit.map(Int.init) ?? 800
        freeTextValues[element.name] = String(value.prefix(max(0, limit)))
    }

    /// Whether the current node's button may be pressed: a menu that requires a
    /// multi-select needs at least one checked row, and a patterned free-text answer
    /// must match its pattern.
    var canPressButton: Bool {
        guard let node = currentNode, !isSubmitting else { return false }
        if node.isMultiSelectRequired {
            for element in node.inputElements where element.isCheckbox {
                if checkboxSelections[element.name]?.isEmpty ?? true { return false }
            }
        }
        for element in node.inputElements where element.isFreeText {
            let value = freeText(element).trimmingCharacters(in: .whitespacesAndNewlines)
            if let pattern = element.freeTextPattern, !pattern.isEmpty, !value.isEmpty,
               let regex = try? NSRegularExpression(pattern: pattern),
               regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) == nil {
                return false
            }
        }
        return true
    }

    /// The collected values, in the order the visited nodes presented their elements.
    func elementValues() -> [ReportElementValue] {
        guard let menu else { return [] }
        var values: [ReportElementValue] = []
        for nodeID in breadcrumbs {
            guard let node = menu.node(nodeID) else { continue }
            for element in node.inputElements {
                switch element.kind {
                case "checkbox":
                    let selected = checkboxSelections[element.name] ?? []
                    let rows = element.checkboxOptions.filter { selected.contains($0.first ?? "") }
                    if !rows.isEmpty {
                        values.append(ReportElementValue(name: element.name, rows: rows))
                    }
                case "dropdown":
                    if let value = dropdownSelections[element.name] {
                        values.append(ReportElementValue(name: element.name, value: value))
                    }
                case "free_text":
                    let value = freeText(element).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !value.isEmpty {
                        values.append(ReportElementValue(name: element.name, value: value))
                    }
                default:
                    break
                }
            }
        }
        return values
    }
}

/// The native sheet for one report: the questionnaire node Discord sent, or the
/// reasons fallback when no menu could be loaded, ending at Discord's success node.
struct ReportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    var target: ReportTarget
    /// What the preview element shows, when the caller has it (a display name, or the
    /// message text); Discord shows the reported thing itself in the official client.
    var preview: String?
    @State private var flow: ReportFlow?

    var body: some View {
        Group {
            if let flow {
                content(flow)
            } else {
                ProgressView()
                    .frame(width: 320, height: 180)
            }
        }
        .frame(width: 400)
        .task(id: target.id) {
            if flow == nil {
                let created = ReportFlow(target: target, service: model.service)
                flow = created
                await created.start()
            }
        }
        .paneMotion(value: flow?.phase)
        .paneMotion(value: flow?.currentNodeID)
    }

    @ViewBuilder private func content(_ flow: ReportFlow) -> some View {
        switch flow.phase {
        case .loading:
            VStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(LocalizedString.string("report.loading"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 180)
            .padding(20)
        case .menu:
            if let node = flow.currentNode {
                menuNode(flow, node)
            }
        case .reasons:
            reasonsList(flow)
        case .success:
            successView(flow)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 12) {
                Text(LocalizedString.string("report.failedTitle")).font(.headline)
                Text(message).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button(LocalizedString.string("common.cancel")) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button(LocalizedString.string("report.retry")) {
                        Task { await flow.start() }
                    }
                    .buttonStyle(.mainAction)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(width: 360)
        }
    }

    private func menuNode(_ flow: ReportFlow, _ node: ReportNode) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(node.header).font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if let subheader = node.subheader, !subheader.isEmpty {
                    Text(subheader).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let info = node.info, !info.isEmpty {
                    Text(info).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            SheetScrollView(margin: 20) {
                VStack(alignment: .leading, spacing: 14) {
                    if !node.children.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(node.children) { child in
                                Button {
                                    Task { await flow.choose(child) }
                                } label: {
                                    HStack(spacing: 8) {
                                        Text(child.name)
                                        Spacer(minLength: 0)
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                                .buttonStyle(.plainHand)
                                .disabled(flow.isSubmitting)
                            }
                        }
                    }
                    ForEach(node.elements, id: \.name) { element in
                        elementView(flow, element)
                    }
                }
            }
            .frame(maxHeight: 380)
            if let error = flow.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(LocalizedString.string("common.cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(flow.isSubmitting)
                Spacer()
                if flow.isSubmitting { ProgressView().controlSize(.small) }
                primaryButton(flow, node)
            }
        }
        .padding(20)
    }

    @ViewBuilder private func primaryButton(_ flow: ReportFlow, _ node: ReportNode) -> some View {
        if node.buttonType == "submit" || node.isAutoSubmit {
            Button(LocalizedString.string("report.submit")) {
                Task { await flow.submit() }
            }
            .buttonStyle(.mainAction)
            .keyboardShortcut(.defaultAction)
            .disabled(!flow.canPressButton)
        } else if node.buttonType == "next" {
            Button(LocalizedString.string("report.continue")) {
                Task { await flow.pressButton() }
            }
            .buttonStyle(.mainAction)
            .keyboardShortcut(.defaultAction)
            .disabled(!flow.canPressButton)
        }
    }

    @ViewBuilder private func elementView(_ flow: ReportFlow, _ element: ReportElement) -> some View {
        if element.isCheckbox {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(element.checkboxOptions.enumerated()), id: \.offset) { _, row in
                    Toggle(isOn: Binding(
                        get: { flow.isChecked(element, row: row) },
                        set: { _ in flow.toggleCheckbox(element, row: row) })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(row.count > 1 ? row[1] : row.first ?? "")
                            if row.count > 2, !row[2].isEmpty {
                                Text(row[2]).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(flow.isSubmitting)
                }
            }
        } else if element.isDropdown {
            VStack(alignment: .leading, spacing: 6) {
                if let title = element.dropdownTitle, !title.isEmpty {
                    Text(title).font(.callout.weight(.medium))
                }
                Picker(element.dropdownTitle ?? element.name, selection: Binding(
                    get: { flow.dropdownSelection(element) ?? "" },
                    set: { value in
                        if value.isEmpty { flow.setDropdownSelection(element, value: value) }
                        else { flow.setDropdownSelection(element, value: value) }
                    })) {
                    Text(LocalizedString.string("report.dropdownPlaceholder")).tag("")
                    ForEach(element.dropdownOptions) { option in
                        Text(option.label.isEmpty ? option.value : option.label).tag(option.value)
                    }
                }
                .labelsHidden()
                .disabled(flow.isSubmitting)
            }
        } else if element.isFreeText {
            VStack(alignment: .leading, spacing: 6) {
                if let title = element.freeTextTitle ?? element.freeTextSubtitle, !title.isEmpty {
                    Text(title).font(.callout.weight(.medium))
                }
                if let subtitle = element.freeTextSubtitle, element.freeTextTitle != nil, !subtitle.isEmpty {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                TextEditor(text: Binding(
                    get: { flow.freeText(element) },
                    set: { flow.setFreeText(element, value: $0) }))
                    .font(.callout)
                    .frame(height: CGFloat(max(2, element.freeTextRows ?? 3)) * 20)
                    .scrollContentBackground(.hidden)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary))
                    .accessibilityLabel(element.freeTextTitle ?? element.freeTextPlaceholder ?? "")
                    .disabled(flow.isSubmitting)
                if let limit = element.freeTextCharacterLimit {
                    Text(LocalizedString.string("report.characterCount",
                                                 flow.freeText(element).count, Int(limit)))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        } else if element.isText {
            VStack(alignment: .leading, spacing: 4) {
                if let header = element.textHeader, !header.isEmpty {
                    Text(header).font(.callout.weight(.medium))
                }
                if let body = element.textBody, !body.isEmpty {
                    Text(body).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else if element.kind.contains("preview"), let preview, !preview.isEmpty {
            Text(preview)
                .font(.callout)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func reasonsList(_ flow: ReportFlow) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(LocalizedString.string("report.reasonsTitle")).font(.title3.weight(.semibold))
                Text(LocalizedString.string("report.reasonsHint"))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SheetScrollView(margin: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(flow.reasons) { reason in
                        Button {
                            Task { await flow.submit(reason: reason) }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(reason.label)
                                if !reason.descriptionText.isEmpty {
                                    Text(reason.descriptionText)
                                        .font(.caption).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plainHand)
                        .disabled(flow.isSubmitting)
                    }
                }
            }
            .frame(maxHeight: 340)
            if let error = flow.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Button(LocalizedString.string("common.cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(flow.isSubmitting)
                Spacer()
                if flow.isSubmitting { ProgressView().controlSize(.small) }
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private func successView(_ flow: ReportFlow) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(flow.successNode?.header ?? LocalizedString.string("report.successTitle"),
                  systemImage: "checkmark.circle.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)
            Text(flow.successNode?.subheader ?? LocalizedString.string("report.successHint"))
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(LocalizedString.string("menu.done")) { dismiss() }
                    .buttonStyle(.mainAction)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 360)
        .accessibilityElement(children: .combine)
    }
}
