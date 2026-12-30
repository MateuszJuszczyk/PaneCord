import SwiftUI

/// The places the account is signed in and the applications it has authorized. Both
/// lists are read on every open, so a change made elsewhere shows up.
struct SessionsPane: View {
    @Environment(AppModel.self) private var model
    @State private var confirming: Confirmation?

    /// What the confirmation dialog is about to revoke.
    private enum Confirmation: Identifiable {
        case session(ActiveSession)
        case application(AuthorizedApplication)

        var id: String {
            switch self {
            case .session(let session): "session-\(session.id)"
            case .application(let application): "application-\(application.id)"
            }
        }

        var name: String {
            switch self {
            case .session(let session): session.client.isEmpty ? session.platform : session.client
            case .application(let application): application.name
            }
        }
    }

    var body: some View {
        Form {
            Section(LocalizedString.string("sessions.devicesSection")) {
                if model.activeSessions.isEmpty && model.isLoadingSessions {
                    ProgressView().controlSize(.small)
                } else if model.activeSessions.isEmpty {
                    Text(LocalizedString.string("sessions.devicesEmpty"))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(model.activeSessions) { session in
                        sessionRow(session)
                    }
                }
            }
            Section(LocalizedString.string("sessions.appsSection")) {
                if model.authorizedApplications.isEmpty && model.isLoadingSessions {
                    ProgressView().controlSize(.small)
                } else if model.authorizedApplications.isEmpty {
                    Text(LocalizedString.string("sessions.appsEmpty"))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(model.authorizedApplications) { application in
                        applicationRow(application)
                    }
                }
            }
            if let error = model.sessionsError {
                Section {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .task { await model.loadSessions() }
        .confirmationDialog(
            confirming.map { LocalizedString.string("sessions.revokeTitle", $0.name) }
                ?? LocalizedString.string("sessions.revokeTitleFallback"),
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible
        ) {
            if let confirming {
                Button(LocalizedString.string("sessions.revoke"), role: .destructive) { revoke(confirming) }
            }
            Button(LocalizedString.string("sessions.cancel"), role: .cancel) { confirming = nil }
        } message: {
            Text(LocalizedString.string("sessions.revokeDetail"))
        }
    }

    private func sessionRow(_ session: ActiveSession) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol(for: session.platform))
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(.secondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(session.client.isEmpty ? LocalizedString.string("sessions.unknownClient") : session.client)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    if session.isCurrent {
                        badge(LocalizedString.string("sessions.currentBadge"))
                    }
                }
                if !session.detail.isEmpty {
                    Text(session.detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if !session.isCurrent {
                Button(LocalizedString.string("sessions.revoke")) { confirming = .session(session) }.tint(.red)
                    .controlSize(.small)
                    .disabled(model.isLoadingSessions)
            }
        }
        .padding(.vertical, 2)
    }

    private func applicationRow(_ application: AuthorizedApplication) -> some View {
        HStack(spacing: 10) {
            MediaImage(url: iconURL(application), size: 28, initials: initials(application.name))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(application.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    if application.isBot {
                        badge(LocalizedString.string("sessions.botBadge"))
                    }
                }
                if !application.description.isEmpty {
                    Text(application.description)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if let scopes = application.scopeSummary {
                    Text(LocalizedString.string("sessions.scopes", scopes))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Button(LocalizedString.string("sessions.revoke")) { confirming = .application(application) }.tint(.red)
                .controlSize(.small)
                .disabled(model.isLoadingSessions)
        }
        .padding(.vertical, 2)
    }

    private func badge(_ text: String) -> some View {
        let accent = model.appearance.accent
        return Text(text)
            .font(.system(size: 8.5, weight: .bold))
            .foregroundStyle(accent.contrastingForeground)
            .padding(.horizontal, 3).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 3).fill(accent == .monochrome ? Color.primary.opacity(0.16) : accent.color))
    }

    /// A platform Discord reports, or a generic device when it reports none.
    private func symbol(for platform: String) -> String {
        switch platform.lowercased() {
        case "desktop": "desktopcomputer"
        case "mobile": "iphone"
        case "web": "globe"
        default: "questionmark.circle"
        }
    }

    /// Discord reports an icon hash, so the CDN URL is built here.
    private func iconURL(_ application: AuthorizedApplication) -> URL? {
        guard let icon = application.icon, !icon.isEmpty else { return nil }
        return URL(string: "https://cdn.discordapp.com/app-icons/\(application.id)/\(icon).png?size=64")
    }

    private func initials(_ name: String) -> String {
        let letters = name.split(separator: " ").prefix(2).compactMap(\.first)
        return letters.isEmpty ? "?" : String(letters).uppercased()
    }

    private func revoke(_ confirmation: Confirmation) {
        confirming = nil
        switch confirmation {
        case .session(let session):
            Task { await model.revokeSession(session.id) }
        case .application(let application):
            Task { await model.revokeAuthorizedApplication(application.id) }
        }
    }
}
