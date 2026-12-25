import SwiftUI

/// What the account and its servers have today. Display only: every change happens on discord.com.
public struct NitroBoostsStatus: Equatable, Sendable {
    public struct Server: Identifiable, Equatable, Sendable {
        public let id: Snowflake
        public var name: String
        /// Boost level 0...3, `nil` when Discord has not reported it.
        public var tier: Int?
        public var boosts: Int?

        public init(id: Snowflake, name: String, tier: Int?, boosts: Int?) {
            self.id = id; self.name = name; self.tier = tier; self.boosts = boosts
        }
    }

    /// Discord's `premium_type`: 0 none, 1 Nitro Classic, 2 Nitro, 3 Nitro Basic.
    public var premiumType: Int?
    public var servers: [Server]

    public init(premiumType: Int?, servers: [Server]) {
        self.premiumType = premiumType
        // Most boosted first: those are the servers someone opens this pane to check.
        self.servers = servers.sorted {
            let left = ($0.boosts ?? -1, $0.tier ?? -1), right = ($1.boosts ?? -1, $1.tier ?? -1)
            if left != right { return left > right }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    var subscriptionTitle: String {
        let key = switch premiumType {
        case 0: "nitro.status.none"
        case 1: "nitro.status.classic"
        case 2: "nitro.status.nitro"
        case 3: "nitro.status.basic"
        default: "nitro.status.unknown"
        }
        return LocalizedString.string(key)
    }
}

extension NitroBoostsStatus.Server {
    var detail: String {
        guard tier != nil || boosts != nil else { return LocalizedString.string("nitro.server.unknown") }
        return [
            tier.map { $0 > 0 ? LocalizedString.string("nitro.server.level", Int64($0))
                              : LocalizedString.string("nitro.server.noLevel") },
            boosts.map { LocalizedString.string("nitro.server.boosts", Int64($0)) },
        ].compactMap { $0 }.joined(separator: " · ")
    }
}

extension ExternalURLRouter {
    /// The button text never names the host, so the policy asks before leaving the app.
    func openNitro(label: String) {
        open(ExternalHandoff.nitroURL, labels: [label])
    }
}

struct NitroBoostsPane: View {
    @Environment(AppModel.self) private var model
    @State private var status: NitroBoostsStatus?
    @State private var loaded = false

    var body: some View {
        NitroBoostsContent(status: status, loading: !loaded, refresh: { Task { await load() } },
                           open: { ExternalURLRouter.shared.openNitro(label: $0) })
            .task(id: model.currentUser?.id) { await load() }
    }

    private func load() async {
        status = await model.service.nitroBoostsStatus()
        loaded = true
    }
}

struct NitroBoostsContent: View {
    var status: NitroBoostsStatus?
    var loading: Bool
    var refresh: () -> Void
    var open: (String) -> Void

    var body: some View {
        if loading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let status {
            Form {
                Section(LocalizedString.string("nitro.subscription.section")) {
                    Text(status.subscriptionTitle)
                    if status.premiumType == nil {
                        Button(LocalizedString.string("nitro.retry"), action: refresh)
                    }
                    openButton
                }
                Section(LocalizedString.string("nitro.servers.section")) {
                    if status.servers.isEmpty {
                        Text(LocalizedString.string("nitro.servers.empty")).foregroundStyle(.secondary)
                    }
                    ForEach(status.servers) { server in
                        LabeledContent(server.name) { Text(server.detail) }
                    }
                    if !status.servers.isEmpty { openButton }
                }
                Section {
                    Text(LocalizedString.string("nitro.readOnly")).font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        } else {
            VStack(spacing: 10) {
                Text(LocalizedString.string("nitro.unavailable")).foregroundStyle(.secondary)
                Button(LocalizedString.string("nitro.retry"), action: refresh)
                openButton
            }
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var openButton: some View {
        let title = LocalizedString.string("nitro.openOnDiscord")
        return Button(title) { open(title) }
    }
}
