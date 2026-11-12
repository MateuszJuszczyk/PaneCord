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
    var lastAdd: [String: Any]?
    init(current: Bool = false, exists: Bool = true) {
        if exists {
            item = [kSecValueData as String: Data("synthetic-session".utf8)]
            if current { item?[kSecAttrGeneric as String] = SessionKeychain.aclSchema }
        }
    }
    func copy(_ query: [String: Any]) -> (OSStatus, Any?) {
        operations.append("copy")
        #expect(query[kSecReturnData as String] as? Bool == true)
        #expect(query[kSecReturnAttributes as String] as? Bool == true)
        if copyStatus != errSecSuccess { return (copyStatus, nil) }
        return item.map { (errSecSuccess, $0) } ?? (errSecItemNotFound, nil)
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
        #expect(values[kSecAttrGeneric as String] == nil)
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

@Test func legacyCredentialIsRecreatedOnce() throws {
    let backend = FakeKeychain()
    let store = SessionKeychain(backend: backend)
    #expect(try store.load() == "synthetic-session")
    #expect(backend.operations == ["copy", "delete", "add"])
    #expect(backend.lastAdd?[kSecAttrGeneric as String] as? Data == SessionKeychain.aclSchema)
    #expect(backend.lastAdd?[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
    #expect(backend.lastAdd?[kSecAttrAccess as String] == nil)
    #expect(try store.load() == "synthetic-session")
    #expect(backend.operations == ["copy", "delete", "add", "copy"])
    #expect(!store.requiresLoginAfterRestart)
}

@Test func failedMigrationRetainsTokenWithoutClaimingPersistence() throws {
    let backend = FakeKeychain(); backend.addStatus = errSecInteractionNotAllowed
    let store = SessionKeychain(backend: backend)
    #expect(try store.load() == "synthetic-session")
    #expect(try store.load() == "synthetic-session")
    #expect(store.requiresLoginAfterRestart)
    #expect(backend.item == nil)
    #expect(backend.operations == ["copy", "delete", "add"])
    backend.addStatus = errSecSuccess
    try store.save("synthetic-session")
    #expect(!store.requiresLoginAfterRestart)
    try store.remove()
    #expect(try store.load() == nil)
}

@Test func saveRecreatesLegacyButUpdatesCurrentEntry() throws {
    for current in [false, true] {
        let backend = FakeKeychain(current: current)
        let store = SessionKeychain(backend: backend)
        try store.save("replacement")
        #expect(backend.operations == (current ? ["copy", "update"] : ["copy", "delete", "add"]))
        #expect(try store.load() == "replacement")
    }
}

@Test func failedDeleteDoesNotAddOrStampLegacyEntry() throws {
    let backend = FakeKeychain(); backend.deleteStatus = errSecAuthFailed
    let store = SessionKeychain(backend: backend)
    #expect(try store.load() == "synthetic-session")
    #expect(store.requiresLoginAfterRestart)
    #expect(backend.operations == ["copy", "delete"])
    #expect(backend.item?[kSecAttrGeneric as String] == nil)
    #expect(throws: KeychainFailure.self) { try store.save("replacement") }
    #expect(try store.load() == "replacement")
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
    #expect(backend.operations == ["copy", "update"])
    #expect(store.requiresLoginAfterRestart)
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
    #expect(backend.operations == ["copy", "copy"])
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
    #expect(backend.operations == ["copy", "update", "add"])
    #expect(try store.load() == "replacement")
    #expect(!store.requiresLoginAfterRestart)
}
