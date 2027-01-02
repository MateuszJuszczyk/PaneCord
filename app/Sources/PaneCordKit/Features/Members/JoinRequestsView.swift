import SwiftUI

/// The guild's join requests: the people waiting for approval, the ones already decided and
/// the ones withdrawn. Discord only offers this for a guild that requires approval to join,
/// so an empty list is the normal case for most servers.
struct JoinRequestsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    @State private var status: JoinRequestStatus = .submitted
    @State private var loading = true
    @State private var retry = 0
    @State private var expanded: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("members.requests.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("members.requests.done")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Divider()
            Picker(LocalizedString.string("members.requests.statusField"), selection: $status) {
                ForEach(JoinRequestStatus.allCases, id: \.self) { value in
                    Text(value.title).tag(value)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if loading {
                ProgressView(LocalizedString.string("members.requests.loading"))
                    .frame(maxWidth: .infinity, alignment: .center)
            } else if requests.isEmpty {
                Text(model.joinRequestError ?? LocalizedString.string("members.requests.empty"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.joinRequestError != nil {
                    Button(LocalizedString.string("members.requests.tryAgain")) { retry += 1 }
                        .controlSize(.small)
                }
            } else {
                SheetScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(requests) { row($0) }
                    }
                }
                .frame(height: 340)
                if model.hasMoreJoinRequests(guild: guild, status: status) {
                    Button {
                        Task { await model.loadMoreJoinRequests(guild: guild, status: status) }
                    } label: {
                        if model.isLoadingMoreJoinRequests {
                            ProgressView().controlSize(.small)
                        } else {
                            Text(LocalizedString.string("members.requests.loadMore"))
                        }
                    }
                    .controlSize(.small)
                    .disabled(model.isLoadingMoreJoinRequests)
                }
                if let error = model.joinRequestError {
                    HStack(spacing: 8) {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                        Button(LocalizedString.string("members.requests.tryAgain")) { retry += 1 }
                            .controlSize(.small)
                    }
                }
            }
            Text(LocalizedString.string("members.requests.note"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 640)
        .task(id: TaskKey(status: status, retry: retry)) { await load() }
    }

    /// The task identity, so a status change and a retry both re-read.
    private struct TaskKey: Hashable {
        var status: JoinRequestStatus
        var retry: Int
    }

    private var requests: [GuildJoinRequest] {
        model.joinRequests(guild: guild, status: status)
    }

    private func row(_ request: GuildJoinRequest) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "person.crop.circle.badge.questionmark")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary))
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(request.applicantName)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                        if let status = request.status { badge(status.title) }
                        if let createdAt = request.createdAt {
                            Text(createdAt, format: .dateTime.day().month().hour().minute())
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let actionedAt = request.actionedAt {
                        Text(LocalizedString.string("members.requests.actionedAt",
                                                    actionedAt.localized(date: .abbreviated, time: .shortened)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if request.isPending {
                    Button(LocalizedString.string("members.requests.approve")) {
                        Task { await decide(request, .approve) }
                    }
                    .controlSize(.small)
                    .disabled(model.isLoadingJoinRequests)
                    Button(LocalizedString.string("members.requests.reject")) {
                        Task { await decide(request, .reject) }
                    }
                    .controlSize(.small)
                    .disabled(model.isLoadingJoinRequests)
                    Button(LocalizedString.string("members.requests.withdraw")) {
                        Task { await withdraw(request) }
                    }
                    .controlSize(.small)
                    .disabled(model.isLoadingJoinRequests)
                }
            }
            if !request.formResponses.isEmpty {
                Button(expanded.contains(request.id)
                       ? LocalizedString.string("members.requests.hideAnswers")
                       : LocalizedString.string("members.requests.showAnswers", request.formResponses.count)) {
                    if expanded.contains(request.id) { expanded.remove(request.id) }
                    else { expanded.insert(request.id) }
                }
                .buttonStyle(.plainHand)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.leading, 36)
                if expanded.contains(request.id) {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(request.formResponses.enumerated()), id: \.offset) { _, response in
                            VStack(alignment: .leading, spacing: 0) {
                                Text(response.label)
                                    .font(.caption.weight(.semibold))
                                Text(response.answer.isEmpty
                                     ? LocalizedString.string("members.requests.noAnswer")
                                     : response.answer)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(.leading, 36)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(.quaternary))
    }

    private func decide(_ request: GuildJoinRequest, _ action: JoinRequestAction) async {
        await model.decideJoinRequest(request, guild: guild, action: action)
    }

    private func withdraw(_ request: GuildJoinRequest) async {
        await model.deleteJoinRequest(request, guild: guild)
    }

    private func load() async {
        loading = true
        await model.loadJoinRequests(guild: guild, status: status)
        if Task.isCancelled { return }
        loading = false
    }
}
