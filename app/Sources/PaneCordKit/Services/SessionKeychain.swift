import Foundation
import Security

public protocol SessionCredentialStore: Sendable {
    var requiresLoginAfterRestart: Bool { get }
    func load() throws -> String?
    func save(_ token: String) throws
    func remove() throws
}

public extension SessionCredentialStore {
    var requiresLoginAfterRestart: Bool { false }
}

// Internal seam: tests supply only dictionary operations, never Security.framework I/O.
protocol SessionKeychainBackend: Sendable {
    func copy(_ query: [String: Any]) -> (OSStatus, Any?)
    func add(_ attributes: [String: Any]) -> OSStatus
    func update(_ query: [String: Any], values: [String: Any]) -> OSStatus
    func delete(_ query: [String: Any]) -> OSStatus
}

private struct SystemSessionKeychainBackend: SessionKeychainBackend {
    func copy(_ query: [String: Any]) -> (OSStatus, Any?) {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result)
    }
    func add(_ attributes: [String: Any]) -> OSStatus { SecItemAdd(attributes as CFDictionary, nil) }
    func update(_ query: [String: Any], values: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, values as CFDictionary)
    }
    func delete(_ query: [String: Any]) -> OSStatus { SecItemDelete(query as CFDictionary) }
}

public final class SessionKeychain: SessionCredentialStore, @unchecked Sendable {
    // All state and backend operations are serialized, including delete/add migration.
    private let lock = NSLock()
    private let backend: any SessionKeychainBackend
    private var memoryToken: String?
    /// The token this process last read from or wrote to the Keychain. Saving it again is a
    /// no-op: with a changed code signature every Keychain access asks for the password.
    private var persistedToken: String?
    private var persistenceFailed = false
    static let aclSchema = Data("acl-v2".utf8)
    public convenience init() { self.init(backend: SystemSessionKeychainBackend()) }
    init(backend: any SessionKeychainBackend) { self.backend = backend }
    public var requiresLoginAfterRestart: Bool { lock.withLock { persistenceFailed } }
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.panecord.session", kSecAttrAccount as String: "discord"]
    }
    /// Attributes alone never need the item's ACL, so only `load` asks for the secret.
    private func item(withData: Bool) throws -> [String: Any]? {
        var request = query
        request[kSecReturnAttributes as String] = true
        if withData { request[kSecReturnData as String] = true }
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, result) = backend.copy(request)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainFailure(status: status) }
        guard let attributes = result as? [String: Any] else { throw KeychainFailure(status: errSecDecode) }
        return attributes
    }
    private func isCurrent(_ item: [String: Any]) -> Bool {
        item[kSecAttrGeneric as String] as? Data == Self.aclSchema
    }
    private func add(_ token: String) throws {
        var request = query
        request[kSecValueData as String] = Data(token.utf8)
        request[kSecAttrGeneric as String] = Self.aclSchema
        // File-based macOS Keychain uses the creating app's default ACL. Do not
        // copy the old access object. Accessible is not an ACL on that backend.
        request[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        try check(backend.add(request))
    }
    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw KeychainFailure(status: status) }
    }
    private func delete() throws {
        let status = backend.delete(query)
        if status != errSecItemNotFound { try check(status) }
    }
    public func load() throws -> String? {
        try lock.withLock {
            if persistenceFailed, let memoryToken { return memoryToken }
            guard let attributes = try item(withData: true) else { return nil }
            guard let data = attributes[kSecValueData as String] as? Data,
                  let token = String(data: data, encoding: .utf8) else { throw KeychainFailure(status: errSecDecode) }
            memoryToken = token
            if !isCurrent(attributes) {
                do { try delete(); try add(token); persistenceFailed = false; persistedToken = token }
                catch { persistenceFailed = true; persistedToken = nil } // Keep the readable token for this process.
            } else { persistedToken = token }
            return token
        }
    }
    public func save(_ token: String) throws {
        try lock.withLock {
            memoryToken = token
            if !persistenceFailed, persistedToken == token { return }
            do {
                if let attributes = try item(withData: false) {
                    if isCurrent(attributes) {
                        let status = backend.update(query, values: [kSecValueData as String: Data(token.utf8)])
                        if status == errSecItemNotFound { try add(token) }
                        else { try check(status) }
                    } else { try delete(); try add(token) }
                } else { try add(token) }
                persistenceFailed = false
                persistedToken = token
            } catch { persistenceFailed = true; persistedToken = nil; throw error }
        }
    }
    public func remove() throws {
        try lock.withLock {
            // Explicit sign-out must also forget the in-process fallback, even on failure.
            memoryToken = nil
            persistedToken = nil
            try delete()
            persistenceFailed = false
        }
    }
}

public struct KeychainFailure: Error, LocalizedError {
    public let status: OSStatus
    public var errorDescription: String? { "Nie udało się uzyskać dostępu do pęku kluczy (\(status))." }
}
