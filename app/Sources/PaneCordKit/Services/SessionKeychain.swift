import CryptoKit
import Foundation
import LocalAuthentication
import Security

public protocol SessionCredentialStore: Sendable {
    var requiresLoginAfterRestart: Bool { get }
    func persistedCredential() throws -> String?
    func load() throws -> String?
    func save(_ token: String) throws
    func remove() throws
}

public extension SessionCredentialStore {
    func persistedCredential() throws -> String? { try load() }
    var requiresLoginAfterRestart: Bool { false }
}

// Internal seam: tests supply only dictionary operations, never Security.framework I/O.
protocol SessionKeychainBackend: Sendable {
    func copy(_ query: [String: Any]) -> (OSStatus, Any?)
    func add(_ attributes: [String: Any]) -> OSStatus
    func update(_ query: [String: Any], values: [String: Any]) -> OSStatus
    func delete(_ query: [String: Any]) -> OSStatus
}

// A changed ad-hoc signature cannot authorize an old secret. Signed releases
// share a slot per leaf certificate, independent of version, path and code hash.
// Probe only the public attributes of 0.1.0 items, never their password or ACL.
enum CredentialSlot {
    static let suffix: String = {
        var code: SecCode?
        var file: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &file) == errSecSuccess, let file,
              SecCodeCopySigningInformation(file, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let chain = (info as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = chain.first else { return ".local" }
        return "." + SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02x", $0) }.joined()
    }()

    static func forbidPrompts(_ request: inout [String: Any]) {
        let context = LAContext()
        context.interactionNotAllowed = true
        request[kSecUseAuthenticationContext as String] = context
    }

    static func hasLegacyItem(_ query: [String: Any], service: String, backend: any SessionKeychainBackend) throws -> Bool {
        var request = query
        request[kSecAttrService as String] = service
        request[kSecReturnAttributes as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        forbidPrompts(&request)
        let (status, _) = backend.copy(request)
        switch status {
        case errSecSuccess, errSecAuthFailed: return true
        case errSecItemNotFound: return false
        default: throw KeychainFailure(status: status, readingLogin: true)
        }
    }
}

struct PreviousLogin: LocalizedError {
    var errorDescription: String? { LocalizedString.string("session.previousLogin") }
}

public final class SessionKeychain: SessionCredentialStore, @unchecked Sendable {
    // All state and backend operations are serialized, including in-place migration.
    private let lock = NSLock()
    private let backend: any SessionKeychainBackend
    private var memoryToken: String?
    /// The token this process last read from or wrote to the Keychain. Saving it again is a
    /// no-op: with a changed code signature every Keychain access asks for the password.
    private var persistedToken: String?
    private var persistenceFailed = false
    static let aclSchema = Data("acl-v2".utf8)
    private let suffix: String
    private let defaults: UserDefaults?
    private var noticeKey: String { "PaneCord.previousLogin" + suffix }
    public convenience init() {
        self.init(backend: SystemKeychainBackend(), suffix: CredentialSlot.suffix, defaults: .standard)
    }
    init(backend: any SessionKeychainBackend, suffix: String = "", defaults: UserDefaults? = nil) {
        self.backend = backend
        self.suffix = suffix
        self.defaults = defaults
    }
    var usesSystemKeychain: Bool { backend is SystemKeychainBackend }
    public var requiresLoginAfterRestart: Bool { lock.withLock { persistenceFailed } }
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.panecord.session" + suffix, kSecAttrAccount as String: "discord"]
    }
    /// Attributes alone never need the item's ACL, so only `load` asks for the secret.
    private func item(withData: Bool) throws -> [String: Any]? {
        var request = query
        request[kSecReturnAttributes as String] = true
        if withData { request[kSecReturnData as String] = true }
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        CredentialSlot.forbidPrompts(&request)
        let (status, result) = backend.copy(request)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainFailure(status: status, readingLogin: withData) }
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
    // A failed save can leave the previous account on disk and the new one in memory.
    public func persistedCredential() throws -> String? {
        try lock.withLock {
            guard let attributes = try item(withData: true) else { return nil }
            guard let data = attributes[kSecValueData as String] as? Data,
                  let token = String(data: data, encoding: .utf8) else { throw KeychainFailure(status: errSecDecode) }
            return token
        }
    }

    public func load() throws -> String? {
        try lock.withLock {
            if persistenceFailed, let memoryToken { return memoryToken }
            guard let attributes = try item(withData: true) else {
                if let defaults, !defaults.bool(forKey: noticeKey),
                   try CredentialSlot.hasLegacyItem(query, service: "app.panecord.session", backend: backend) {
                    defaults.set(true, forKey: noticeKey)
                    throw PreviousLogin()
                }
                return nil
            }
            guard let data = attributes[kSecValueData as String] as? Data,
                  let token = String(data: data, encoding: .utf8) else { throw KeychainFailure(status: errSecDecode) }
            memoryToken = token
            if !isCurrent(attributes) {
                // The system backend pairs the marker with a fresh access
                // object. The item is never deleted on the strength of an
                // add that has not happened yet. A failed update keeps the old,
                // readable item and honestly reports the persistence failure.
                let status = backend.update(query, values: [kSecAttrGeneric as String: Self.aclSchema])
                if status == errSecSuccess {
                    persistenceFailed = false
                    persistedToken = token
                } else {
                    persistenceFailed = true
                    persistedToken = nil
                }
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
                    // One update carries both the new secret and (for a legacy item)
                    // the schema marker, so saving never deletes first and hopes the
                    // add lands; a failure leaves the previous entry untouched.
                    var values: [String: Any] = [kSecValueData as String: Data(token.utf8)]
                    if !isCurrent(attributes) { values[kSecAttrGeneric as String] = Self.aclSchema }
                    let status = backend.update(query, values: values)
                    if status == errSecItemNotFound { try add(token) }
                    else { try check(status) }
                } else { try add(token) }
                defaults?.set(true, forKey: noticeKey)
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
    private let readingLogin: Bool
    init(status: OSStatus, readingLogin: Bool = false) {
        self.status = status
        self.readingLogin = readingLogin
    }
    public var errorDescription: String? {
        if readingLogin && status == errSecAuthFailed { return PreviousLogin().errorDescription }
        if readingLogin && status == errSecInteractionNotAllowed { return LocalizedString.string("session.unlockKeychain") }
        return "Nie udało się uzyskać dostępu do pęku kluczy (\(status))."
    }
}
