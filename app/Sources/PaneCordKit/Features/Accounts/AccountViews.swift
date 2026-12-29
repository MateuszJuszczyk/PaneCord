import SwiftUI

private struct AccountSessionKey: EnvironmentKey {
    static let defaultValue: AppSession? = nil
}

extension EnvironmentValues {
    /// The app session, for views that switch accounts. Nil in previews and mock sessions.
    public var accountSession: AppSession? {
        get { self[AccountSessionKey.self] }
        set { self[AccountSessionKey.self] = newValue }
    }
}

extension SavedAccount {
    /// A `User` for the shared avatar view. The hue only matters until the image loads.
    var avatarUser: User {
        User(id: id, username: username, displayName: displayName.isEmpty ? username : displayName,
             avatarHue: Double(id % 360) / 360, status: .unknown, avatarURL: avatarURL)
    }

    public var title: String {
        if !displayName.isEmpty { return displayName }
        return username.isEmpty ? String(id) : username
    }
}

struct AccountAvatar: View {
    let account: SavedAccount
    var size: CGFloat = 28
    var body: some View {
        AvatarView(user: account.avatarUser, size: size).accessibilityHidden(true)
    }
}

/// What the window shows while an account loads after a switch or a reconnect. It reserves
/// the whole window so nothing from the previous account or the sign-in screen flashes.
public struct AccountSwitchingView: View {
    let account: SavedAccount
    let status: String

    public init(account: SavedAccount, status: String) {
        self.account = account; self.status = status
    }

    public var body: some View {
        VStack(spacing: 14) {
            AccountAvatar(account: account, size: 72)
            Text(LocalizedString.string("accounts.switchingTo", account.title)).font(.title3.weight(.semibold))
            ProgressView().controlSize(.regular)
            Text(status).font(.callout).foregroundStyle(.secondary)
                .contentTransition(.opacity)
                .paneMotion(value: status, duration: 0.15)
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityElement(children: .combine)
    }
}

/// The neutral surface while launch resolves whether a saved session exists, so a
/// returning account never sees the sign-in screen flash before the main window.
public struct SessionRestoringView: View {
    let status: String

    public init(status: String) {
        self.status = status
    }

    public var body: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large)
            Text(status)
                .font(.callout).foregroundStyle(.secondary)
                .contentTransition(.opacity)
                .paneMotion(value: status, duration: 0.15)
                .accessibilityAddTraits(.updatesFrequently)
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityElement(children: .combine)
    }
}

/// The account list inside the status popover: the other saved accounts, Add Account and
/// removal. Discord calls this "Switch Accounts".
struct AccountSwitcherSection: View {
    let session: AppSession
    let dismiss: () -> Void
    @State private var removing: SavedAccount?

    var body: some View {
        let others = session.savedAccounts.filter { $0.id != session.activeAccountID }
        VStack(alignment: .leading, spacing: 8) {
            Text(LocalizedString.string("accounts.switch")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(others) { account in
                Button {
                    dismiss()
                    session.switchAccount(to: account.id)
                } label: {
                    HStack(spacing: 8) {
                        AccountAvatar(account: account, size: 22)
                        Text(account.title).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .contextMenu {
                    Button(LocalizedString.string("accounts.remove"), role: .destructive) { removing = account }
                }
            }
            Button {
                dismiss()
                session.beginAddingAccount()
            } label: {
                Label(LocalizedString.string("accounts.add"), systemImage: "plus.circle")
            }
            .disabled(!session.canAddAccount)
            .help(session.canAddAccount ? "" : LocalizedString.string("accounts.full", Int64(AccountRoster.maximum)))
        }
        .confirmationDialog(
            LocalizedString.string("accounts.removeConfirm", removing?.title ?? ""),
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible
        ) {
            Button(LocalizedString.string("accounts.remove"), role: .destructive) {
                if let account = removing, account.id != session.activeAccountID, session.switchingTo == nil {
                    session.removeAccount(account.id)
                }
                removing = nil
            }
            Button(LocalizedString.string("common.cancel"), role: .cancel) {}
        } message: {
            Text(LocalizedString.string("accounts.removeDetail"))
        }
    }
}

/// Along the bottom of the sign-in screens: a way back while adding an account, and the
/// accounts already saved on this Mac.
public struct SignInAccountsBar: View {
    let session: AppSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(session: AppSession) { self.session = session }

    public var body: some View {
        let accounts = session.savedAccounts
        VStack(spacing: 8) {
            if session.isAddingAccount {
                Button(LocalizedString.string("accounts.cancelAdd"), systemImage: "chevron.backward") {
                    session.cancelAddingAccount()
                }
                .buttonStyle(.link)
            }
            if !accounts.isEmpty, !session.isAddingAccount {
                Text(LocalizedString.string("accounts.savedHint")).font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    ForEach(accounts) { account in
                        Button { session.switchAccount(to: account.id) } label: {
                            HStack(spacing: 6) { AccountAvatar(account: account, size: 20); Text(account.title).lineLimit(1) }
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }
        }
        .padding(.bottom, 16)
        .animation(reduceMotion ? nil : .paneStandard, value: accounts)
        .animation(reduceMotion ? nil : .paneStandard, value: session.isAddingAccount)
    }
}
