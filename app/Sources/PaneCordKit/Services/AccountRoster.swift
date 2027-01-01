import CryptoKit
import Foundation
import Security

/// One account this Mac can switch to. Only public profile facts are kept here; the token
/// lives in the Keychain under the account's id.
public struct SavedAccount: Codable, Equatable, Identifiable, Hashable, Sendable {
    public let id: Snowflake
    public var username: String
    public var displayName: String
    public var avatarURL: URL?

    public init(id: Snowflake, username: String, displayName: String, avatarURL: URL? = nil) {
        self.id = id; self.username = username; self.displayName = displayName; self.avatarURL = avatarURL
    }
}

/// The session token of each saved account, kept apart from the active-session slot
/// (`SessionCredentialStore`) so a switch can read the target's token without touching the
/// current one.
public protocol AccountTokenStore: Sendable {
    func token(for account: Snowflake) throws -> String?
    /// Like `token(for:)`, but macOS may ask the person whether this build may read it.
    func tokenAskingPermission(for account: Snowflake) throws -> String?
    func save(_ token: String, for account: Snowflake) throws
    func remove(_ account: Snowflake) throws
}

public extension AccountTokenStore {
    func tokenAskingPermission(for account: Snowflake) throws -> String? { try token(for: account) }
}

/// Process-local store for tests and mock sessions: nothing reaches the Keychain.
public final class MemoryAccountTokenStore: AccountTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [Snowflake: String] = [:]
    public init() {}
    public func token(for account: Snowflake) throws -> String? { lock.withLock { tokens[account] } }
    public func save(_ token: String, for account: Snowflake) throws { lock.withLock { tokens[account] = token } }
    public func remove(_ account: Snowflake) throws { _ = lock.withLock { tokens.removeValue(forKey: account) } }
}

/// One generic-password item per account (`app.panecord.account` / the user id), readable only
/// while the Mac is unlocked and never synced.
public final class KeychainAccountTokenStore: AccountTokenStore, @unchecked Sendable {
    private let backend: any SessionKeychainBackend
    private let lock = NSLock()
    private let suffix: String
    public convenience init() { self.init(backend: SystemKeychainBackend(silent: CredentialSlot.suffix != ".local"), suffix: CredentialSlot.suffix) }
    init(backend: any SessionKeychainBackend, suffix: String = "") {
        self.backend = backend
        self.suffix = suffix
    }

    private func query(_ account: Snowflake) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.panecord.account" + suffix, kSecAttrAccount as String: String(account)]
    }

    public func token(for account: Snowflake) throws -> String? { try token(for: account, asking: false) }
    public func tokenAskingPermission(for account: Snowflake) throws -> String? { try token(for: account, asking: true) }

    private func token(for account: Snowflake, asking: Bool) throws -> String? {
        try lock.withLock {
            var request = query(account)
            request[kSecReturnData as String] = true
            request[kSecMatchLimit as String] = kSecMatchLimitOne
            let (status, result) = asking ? backend.copyAskingPermission(request) : backend.copy(request)
            if status == errSecItemNotFound {
                if !suffix.isEmpty,
                   try CredentialSlot.hasLegacyItem(query(account), service: "app.panecord.account", backend: backend) {
                    throw PreviousLogin()
                }
                return nil
            }
            guard status == errSecSuccess else { throw KeychainFailure(status: status, readingLogin: true) }
            guard let data = result as? Data, let token = String(data: data, encoding: .utf8) else {
                throw KeychainFailure(status: errSecDecode)
            }
            // As in `SessionKeychain`: the item becomes this build's own.
            if asking { _ = backend.update(query(account), values: [kSecValueData as String: data]) }
            return token
        }
    }

    public func save(_ token: String, for account: Snowflake) throws {
        try lock.withLock {
            let update = backend.update(query(account), values: [kSecValueData as String: Data(token.utf8)])
            if update == errSecSuccess { return }
            guard update == errSecItemNotFound else { throw KeychainFailure(status: update) }
            var attributes = query(account)
            attributes[kSecValueData as String] = Data(token.utf8)
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let status = backend.add(attributes)
            guard status == errSecSuccess else { throw KeychainFailure(status: status) }
        }
    }

    public func remove(_ account: Snowflake) throws {
        try lock.withLock {
            let status = backend.delete(query(account))
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainFailure(status: status) }
        }
    }
}

/// The Keychain-backed `SessionKeychainBackend`, shared with the session store.
struct SystemKeychainBackend: SessionKeychainBackend {
    // File-based ACL prompts use a process-wide switch. Serialize proxy access
    // too, so it cannot inherit a session operation's temporary setting.
    private static let interactionLock = NSLock()
    let silent: Bool
    init(silent: Bool = false) { self.silent = silent }

    func perform(get: (UnsafeMutablePointer<DarwinBoolean>) -> OSStatus = { SecKeychainGetUserInteractionAllowed($0) },
                 set: (Bool) -> OSStatus = { SecKeychainSetUserInteractionAllowed($0) },
                 _ operation: () -> OSStatus) -> OSStatus {
        Self.interactionLock.withLock {
            guard silent else { return operation() }
            var allowed: DarwinBoolean = false
            let status = get(&allowed)
            guard status == errSecSuccess else { return status }
            guard allowed.boolValue else { return operation() }
            let disabled = set(false)
            guard disabled == errSecSuccess else { return disabled }
            defer { _ = set(true) }
            return operation()
        }
    }

    func copy(_ query: [String: Any]) -> (OSStatus, Any?) {
        var result: CFTypeRef?
        let status = perform { SecItemCopyMatching(query as CFDictionary, &result) }
        return (status, result)
    }
    func copyAskingPermission(_ query: [String: Any]) -> (OSStatus, Any?) {
        SystemKeychainBackend(silent: false).copy(query)
    }
    func add(_ attributes: [String: Any]) -> OSStatus { perform { SecItemAdd(attributes as CFDictionary, nil) } }
    func update(_ query: [String: Any], values: [String: Any]) -> OSStatus {
        var attributes = values
        if values[kSecAttrGeneric as String] as? Data == SessionKeychain.aclSchema {
            // The marker alone does not migrate a legacy file-based Keychain ACL.
            // Apply the default access for this app in the same update. If the
            // backend refuses, leave the original item and report the failure.
            var access: SecAccess?
            let status = SecAccessCreate("PaneCord session" as CFString, nil, &access)
            guard status == errSecSuccess else { return status }
            guard let access else { return errSecParam }
            attributes[kSecAttrAccess as String] = access
        }
        return perform { SecItemUpdate(query as CFDictionary, attributes as CFDictionary) }
    }
    func delete(_ query: [String: Any]) -> OSStatus { perform { SecItemDelete(query as CFDictionary) } }
}

/// The signed-in accounts a person can switch between, at most `maximum` like Discord.
/// The list (public profile facts only) is stored in `UserDefaults`; tokens in `tokens`.
public final class AccountRoster: @unchecked Sendable {
    // Keep a token mutation and its local mark together without holding the
    // roster read lock across a potentially slow credential-store operation.
    private let tokenMutation = NSLock()
    public static let maximum = 5
    private static let key = "PaneCordAccountsV1"

    private let defaults: UserDefaults
    public let tokens: any AccountTokenStore
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard, tokens: any AccountTokenStore = KeychainAccountTokenStore()) {
        self.defaults = defaults
        self.tokens = tokens
    }

    /// The Keychain-backed roster the app uses.
    public static var system: AccountRoster { AccountRoster() }

    /// A roster that never leaves memory, for tests and demo sessions.
    public static func inMemory() -> AccountRoster {
        AccountRoster(defaults: UserDefaults(suiteName: "panecord.roster.\(UUID().uuidString)") ?? .standard,
                      tokens: MemoryAccountTokenStore())
    }

    public var accounts: [SavedAccount] {
        lock.withLock {
            guard let data = defaults.data(forKey: Self.key),
                  let list = try? JSONDecoder().decode([SavedAccount].self, from: data) else { return [] }
            return Array(list.prefix(Self.maximum))
        }
    }

    public var isFull: Bool { accounts.count >= Self.maximum }

    public func account(_ id: Snowflake) -> SavedAccount? { accounts.first { $0.id == id } }

    /// Adds or refreshes one account. Returns false when it is new and the roster is full.
    @discardableResult
    public func upsert(_ account: SavedAccount) -> Bool {
        lock.withLock {
            var list = decodeLocked()
            if let index = list.firstIndex(where: { $0.id == account.id }) {
                guard list[index] != account else { return true }
                list[index] = account
            } else {
                guard list.count < Self.maximum else { return false }
                list.append(account)
            }
            storeLocked(list)
            return true
        }
    }

    /// Forgets one account. The token goes first: if that removal fails, the roster
    /// entry and its mark stay, so the person can simply try forgetting it again
    /// instead of being left with a live credential under no entry.
    public func remove(_ id: Snowflake) throws {
        tokenMutation.lock()
        defer { tokenMutation.unlock() }
        try tokens.remove(id)
        lock.withLock {
            storeLocked(decodeLocked().filter { $0.id != id })
            var marks = defaults.dictionary(forKey: Self.markKey) as? [String: String] ?? [:]
            marks[String(id)] = nil
            defaults.set(marks, forKey: Self.markKey)
            verifiedIDs.remove(id)
        }
    }

    /// Saves the token for `id`, unless this Mac already saved exactly this one. The check uses
    /// a digest kept in `UserDefaults`, so an unchanged token never touches the Keychain: with a
    /// changed code signature every Keychain access asks for the login password.
    public func rememberToken(_ token: String, for id: Snowflake) throws {
        tokenMutation.lock()
        defer { tokenMutation.unlock() }
        let mark = Self.digest(token)
        let (unchanged, verified) = lock.withLock {
            (((defaults.dictionary(forKey: Self.markKey) as? [String: String])?[String(id)] == mark),
             verifiedIDs.contains(id))
        }
        if unchanged {
            if verified { return }
            // The mark can outlive a removed or replaced item. A read failure
            // must propagate without erasing the mark or overwriting that item.
            do {
                if try tokens.token(for: id) == token {
                    _ = lock.withLock { verifiedIDs.insert(id) }
                    return
                }
            } catch is PreviousLogin {
                // A fresh login can populate the new slot even if the old mark matches.
            } catch let failure as KeychainFailure where failure.needsPermission {
                // Another build of the app wrote this item. By the mark it holds this very
                // token, so saving it again loses nothing and makes the item this build's own.
            }
            lock.withLock {
                var marks = defaults.dictionary(forKey: Self.markKey) as? [String: String] ?? [:]
                marks[String(id)] = nil
                defaults.set(marks, forKey: Self.markKey)
            }
        }
        try tokens.save(token, for: id)
        lock.withLock {
            var marks = defaults.dictionary(forKey: Self.markKey) as? [String: String] ?? [:]
            marks[String(id)] = mark
            defaults.set(marks, forKey: Self.markKey)
            verifiedIDs.insert(id)
        }
    }

    /// Accounts whose stored token this process has confirmed exists (see
    /// `rememberToken`); guarded by `lock`.
    private var verifiedIDs: Set<Snowflake> = []

    private static let markKey = "PaneCordAccountTokenMarksV1"
    private static func digest(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private func decodeLocked() -> [SavedAccount] {
        guard let data = defaults.data(forKey: Self.key) else { return [] }
        return (try? JSONDecoder().decode([SavedAccount].self, from: data)) ?? []
    }

    private func storeLocked(_ list: [SavedAccount]) {
        if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: Self.key) }
    }
}
