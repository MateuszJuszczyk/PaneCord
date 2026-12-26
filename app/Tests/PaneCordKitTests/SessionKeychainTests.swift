import Foundation
import Security
import Testing
@testable import PaneCordKit

final class FakeKeychain: SessionKeychainBackend, @unchecked Sendable {
    var item: [String: Any]?
    var operations: [String] = []
    var addStatus = errSecSuccess
    var deleteStatus = errSecSuccess
    var updateStatus = errSecSuccess
    var copyStatus = errSecSuccess
    var legacyStatus: OSStatus?
    var lastAdd: [String: Any]?
    init(current: Bool = false, exists: Bool = true) {
        if exists {
            item = [kSecValueData as String: Data("synthetic-session".utf8)]
            if current { item?[kSecAttrGeneric as String] = SessionKeychain.aclSchema }
        }
    }
    func copy(_ query: [String: Any]) -> (OSStatus, Any?) {
        operations.append("copy")
        if let legacyStatus, let service = query[kSecAttrService as String] as? String,
           ["app.panecord.session", "app.panecord.account"].contains(service) {
            #expect(query[kSecReturnData as String] == nil)
            #expect(query[kSecReturnAttributes as String] as? Bool == true)
            operations[operations.count - 1] = "legacy attributes"
            return (legacyStatus, nil)
        }
        let attributes = query[kSecReturnAttributes as String] as? Bool == true
        let withData = query[kSecReturnData as String] as? Bool == true
        operations[operations.count - 1] = withData ? "copy" : "attributes"
        if copyStatus != errSecSuccess { return (copyStatus, nil) }
        guard var item else { return (errSecItemNotFound, nil) }
        if !withData { item[kSecValueData as String] = nil }
        if !attributes { return (errSecSuccess, item[kSecValueData as String]) }
        return (errSecSuccess, item)
    }
    func add(_ attributes: [String: Any]) -> OSStatus {
        operations.append("add"); lastAdd = attributes
        guard addStatus == errSecSuccess else { return addStatus }
        if item != nil { return errSecDuplicateItem }
        item = attributes
        return errSecSuccess
    }
    func update(_ query: [String: Any], values: [String: Any]) -> OSStatus {
        operations.append("update")
        #expect((values[kSecAttrGeneric as String] as? Data).map { $0 == SessionKeychain.aclSchema } ?? true)
        if updateStatus == errSecItemNotFound { item = nil }
        guard updateStatus == errSecSuccess else { return updateStatus }
        guard item != nil else { return errSecItemNotFound }
        item?.merge(values) { _, new in new }; return errSecSuccess
    }
    func delete(_ query: [String: Any]) -> OSStatus {
        operations.append("delete")
        guard deleteStatus == errSecSuccess else { return deleteStatus }
        item = nil; return errSecSuccess
    }
}

@Test func legacyCredentialIsMigratedInPlaceOnce() throws {
    let backend = FakeKeychain()
    let store = SessionKeychain(backend: backend)
    #expect(try store.load() == "synthetic-session")
    #expect(backend.operations == ["copy", "update"], "migration updates the marker in place, never delete-then-add")
    #expect(backend.item?[kSecAttrGeneric as String] as? Data == SessionKeychain.aclSchema)
    #expect(backend.item?[kSecValueData as String] as? Data == Data("synthetic-session".utf8))
    #expect(try store.load() == "synthetic-session")
    #expect(backend.operations == ["copy", "update", "copy"])
    #expect(!store.requiresLoginAfterRestart)
}

@Test func failedMigrationKeepsTheOldEntryAndHonestlyReportsIt() throws {
    let backend = FakeKeychain(); backend.updateStatus = errSecInteractionNotAllowed
    let store = SessionKeychain(backend: backend)
    #expect(try store.load() == "synthetic-session")
    #expect(try store.load() == "synthetic-session")
    #expect(store.requiresLoginAfterRestart)
    #expect(backend.item?[kSecValueData as String] as? Data == Data("synthetic-session".utf8),
            "the previous entry is retained, not deleted ahead of a failed rewrite")
    #expect(backend.item?[kSecAttrGeneric as String] == nil)
    #expect(backend.operations == ["copy", "update"])
    backend.updateStatus = errSecSuccess
    try store.save("synthetic-session")
    #expect(!store.requiresLoginAfterRestart)
    #expect(backend.item?[kSecAttrGeneric as String] as? Data == SessionKeychain.aclSchema)
    try store.remove()
    #expect(try store.load() == nil)
}

@Test func saveUpdatesLegacyAndCurrentEntriesInPlace() throws {
    for current in [false, true] {
        let backend = FakeKeychain(current: current)
        let store = SessionKeychain(backend: backend)
        try store.save("replacement")
        #expect(backend.operations == ["attributes", "update"])
        #expect(backend.item?[kSecAttrGeneric as String] as? Data == SessionKeychain.aclSchema)
        #expect(try store.load() == "replacement")
    }
}

@Test func failedMigrationUpdateDoesNotStampOrReplaceTheLegacyEntry() throws {
    let backend = FakeKeychain(); backend.updateStatus = errSecAuthFailed
    let store = SessionKeychain(backend: backend)
    #expect(try store.load() == "synthetic-session")
    #expect(store.requiresLoginAfterRestart)
    #expect(backend.operations == ["copy", "update"])
    #expect(backend.item?[kSecAttrGeneric as String] == nil)
    #expect(backend.item?[kSecValueData as String] as? Data == Data("synthetic-session".utf8))
    #expect(throws: KeychainFailure.self) { try store.save("replacement") }
    #expect(try store.load() == "replacement", "the new token survives in memory for this process")
    backend.deleteStatus = errSecAuthFailed
    #expect(throws: KeychainFailure.self) { try store.remove() }
    backend.copyStatus = errSecAuthFailed
    #expect(throws: KeychainFailure.self) { try store.load() }
}

@Test func failedOrdinaryUpdateKeepsOldDiskEntryAndNewMemoryToken() throws {
    let backend = FakeKeychain(current: true); backend.updateStatus = errSecAuthFailed
    let store = SessionKeychain(backend: backend)
    #expect(throws: KeychainFailure.self) { try store.save("replacement") }
    #expect(try store.load() == "replacement")
    #expect(backend.item?[kSecValueData as String] as? Data == Data("synthetic-session".utf8))
    #expect(backend.operations == ["attributes", "update"])
    #expect(store.requiresLoginAfterRestart)
    #expect(try store.persistedCredential() == "synthetic-session")
    try store.remove()
    #expect(try SessionKeychain(backend: backend).load() == nil)
    #expect(!KeychainFailure(status: errSecAuthFailed).localizedDescription.contains("replacement"))
}

@Test func newCredentialFailureAndMissingRemovalAreSafe() throws {
    let backend = FakeKeychain(exists: false); backend.addStatus = errSecDuplicateItem
    let store = SessionKeychain(backend: backend)
    #expect(try store.load() == nil)
    #expect(throws: KeychainFailure.self) { try store.save("replacement") }
    #expect(try store.load() == "replacement")
    #expect(backend.item == nil)
    backend.deleteStatus = errSecItemNotFound
    try store.remove()
    #expect(try store.load() == nil)
    #expect(!store.requiresLoginAfterRestart)
}

@Test func unreadableOrMalformedEntryIsNeverDeleted() throws {
    let backend = FakeKeychain()
    let store = SessionKeychain(backend: backend)
    backend.copyStatus = errSecInteractionNotAllowed
    #expect(throws: KeychainFailure.self) { try store.load() }
    #expect(backend.operations == ["copy"])
    #expect(throws: KeychainFailure.self) { try store.save("replacement") }
    #expect(backend.operations == ["copy", "attributes"])
    #expect(backend.item?[kSecAttrGeneric as String] == nil)
    #expect(try store.load() == "replacement")
    let malformed = FakeKeychain()
    malformed.item = [kSecValueData as String: Data([0xff])]
    #expect(throws: KeychainFailure.self) { try SessionKeychain(backend: malformed).load() }
    #expect(malformed.operations == ["copy"])
}

@Test func disappearedCurrentEntryIsAddedWithoutDeletion() throws {
    let backend = FakeKeychain(current: true)
    backend.updateStatus = errSecItemNotFound
    let store = SessionKeychain(backend: backend)
    try store.save("replacement")
    #expect(backend.operations == ["attributes", "update", "add"])
    #expect(try store.load() == "replacement")
    #expect(!store.requiresLoginAfterRestart)
}

@Test func savingTheTokenAlreadyInTheKeychainTouchesNothing() throws {
    // Each access prompts for the password when the app's signature changed, so launch
    // must read once and not write the same token back after connecting or a reset.
    let backend = FakeKeychain(current: true)
    let store = SessionKeychain(backend: backend)
    #expect(try store.load() == "synthetic-session")
    try store.save("synthetic-session")
    try store.save("synthetic-session")
    #expect(backend.operations == ["copy"])
    try store.save("rotated-session")
    #expect(backend.operations == ["copy", "attributes", "update"])
    try store.save("rotated-session")
    #expect(backend.operations == ["copy", "attributes", "update"])
    try store.remove()
    try store.save("rotated-session")
    #expect(backend.operations == ["copy", "attributes", "update", "delete", "attributes", "add"])
}

@Test func previousLoginIsExplainedOnceWithoutReadingTheOldSecret() throws {
    for status in [errSecSuccess, errSecAuthFailed] {
        let suite = "upgrade.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let backend = FakeKeychain(exists: false)
        backend.legacyStatus = status
        let first = SessionKeychain(backend: backend, suffix: ".signed", defaults: defaults)
        #expect(throws: PreviousLogin.self) { try first.load() }
        let retry = SessionKeychain(backend: backend, suffix: ".signed", defaults: defaults)
        #expect(try retry.load() == nil)
        #expect(backend.operations == ["copy", "legacy attributes", "copy"])
        try retry.save("new")
        #expect(backend.lastAdd?[kSecAttrService as String] as? String == "app.panecord.session.signed")
        let updated = SessionKeychain(backend: backend, suffix: ".signed", defaults: defaults)
        #expect(try updated.load() == "new")
        #expect(!backend.operations.contains("delete"))
    }
}

@Test func missingAndLockedItemsDoNotConsumeTheUpgradeNotice() throws {
    let suite = "upgrade.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let backend = FakeKeychain(exists: false)
    let session = SessionKeychain(backend: backend, suffix: ".signed", defaults: defaults)
    backend.legacyStatus = errSecItemNotFound
    #expect(try session.load() == nil)
    backend.legacyStatus = errSecInteractionNotAllowed
    #expect(throws: KeychainFailure.self) { try session.load() }
    backend.legacyStatus = errSecAuthFailed
    #expect(throws: PreviousLogin.self) { try session.load() }
    #expect(!backend.operations.contains("delete"))
}

@Test func savedAccountCanSignInAgainEvenWhenItsOldMarkMatches() throws {
    let suite = "upgrade.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    try AccountRoster(defaults: defaults, tokens: MemoryAccountTokenStore()).rememberToken("same", for: 42)
    let backend = FakeKeychain(exists: false)
    backend.legacyStatus = errSecAuthFailed
    let tokens = KeychainAccountTokenStore(backend: backend, suffix: ".signed")
    let roster = AccountRoster(defaults: defaults, tokens: tokens)
    #expect(throws: PreviousLogin.self) { try tokens.token(for: 42) }
    try roster.rememberToken("same", for: 42)
    #expect(backend.lastAdd?[kSecAttrService as String] as? String == "app.panecord.account.signed")
    #expect(try KeychainAccountTokenStore(backend: backend, suffix: ".signed").token(for: 42) == "same")
    #expect(!backend.operations.contains("delete"))
}

@Test func signedKeychainOperationRestoresInteractionEvenAfterFailure() {
    for initiallyAllowed in [true, false] {
        var allowed = initiallyAllowed
        let backend = SystemKeychainBackend(silent: true)
        let result = backend.perform(get: {
            $0.pointee = DarwinBoolean(allowed)
            return errSecSuccess
        }, set: {
            allowed = $0
            return errSecSuccess
        }) {
            #expect(!allowed)
            return errSecInteractionNotAllowed
        }
        #expect(result == errSecInteractionNotAllowed)
        #expect(allowed == initiallyAllowed)
    }
    let local = SystemKeychainBackend(silent: false)
    let result = local.perform(get: { _ in errSecParam }, set: { _ in errSecParam }) { errSecSuccess }
    #expect(result == errSecSuccess)
}

@Test func aLockedKeychainIsExplainedWhenSavingToo() {
    let expected = LocalizedString.string("session.unlockKeychain")
    #expect(KeychainFailure(status: errSecInteractionNotAllowed).localizedDescription == expected)
}

@Test func loginBannerPreservesOnlyExactKeychainRecoveryMessages() {
    for message in [PreviousLogin().localizedDescription,
                    KeychainFailure(status: errSecInteractionNotAllowed, readingLogin: true).localizedDescription] {
        #expect(SignInFailureMessage.safeText(message) == message)
        #expect(!SignInFailureMessage.safeText(message + " synthetic-secret").contains("synthetic-secret"))
    }
}
