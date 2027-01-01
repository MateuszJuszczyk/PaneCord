import Foundation
import Observation

struct AccountGIFFavorites: Sendable {
    let version: UInt32
    let favorites: [FavoriteGIF]
}

struct AccountGIFFavoriteChange: Sendable {
    let version: UInt32
    let favorite: FavoriteGIF
    let saved: Bool
}

protocol AccountGIFFavoritesService: Sendable {
    func accountGIFFavorites(account: Snowflake, change: AccountGIFFavoriteChange?) async throws -> AccountGIFFavorites
}

@MainActor @Observable
final class AccountGIFFavoriteStore {
    enum Status { case idle, loading, ready, saving, failed }
    private let service: (any AccountGIFFavoritesService)?
    private(set) var account: Snowflake?
    private(set) var generation: UInt64 = 0
    private(set) var status: Status = .idle
    private(set) var collection: AccountGIFFavorites?
    var showSaveError = false

    init(service: (any AccountGIFFavoritesService)?) { self.service = service }

    /// The entry of a GIF in the account's list, which may name another link to the same file.
    func saved(_ favorite: FavoriteGIF) -> FavoriteGIF? {
        collection?.favorites.first { $0.id == favorite.id } ?? collection?.favorites.first { $0.file == favorite.file }
    }

    var busy: Bool { status == .loading || status == .saving }
    func reset(account: Snowflake?) {
        generation &+= 1
        self.account = account
        collection = nil
        status = .idle
        showSaveError = false
    }

    /// A failed or unconfirmed save requires a deliberate refresh before the next write.
    func open(account: Snowflake) async {
        guard status != .failed else { return }
        await refresh(account: account)
    }

    func refresh(account: Snowflake) async {
        guard self.account == account, !busy else { return }
        let generation = self.generation
        status = .loading
        do {
            guard let service else { throw MessageSearchError.notImplemented }
            let result = try await service.accountGIFFavorites(account: account, change: nil)
            guard self.generation == generation else { return }
            collection = result
            showSaveError = false
            status = .ready
        } catch {
            guard self.generation == generation else { return }
            status = .failed
        }
    }

    func set(_ favorite: FavoriteGIF, saved: Bool, account: Snowflake, generation: UInt64) async {
        guard self.account == account, self.generation == generation, !busy, status != .failed else { return }
        if status == .idle {
            await refresh(account: account)
            guard self.generation == generation else { return }
        }
        guard status == .ready, let collection, let service else {
            showSaveError = true
            return
        }
        if saved && self.saved(favorite) != nil { return }
        guard !saved || favorite.source != nil else { return }
        status = .saving
        do {
            let change = AccountGIFFavoriteChange(version: collection.version, favorite: favorite, saved: saved)
            let result = try await service.accountGIFFavorites(account: account, change: change)
            guard self.generation == generation else { return }
            self.collection = result
            status = .ready
        } catch {
            guard self.generation == generation else { return }
            status = .failed
            showSaveError = true
        }
    }
}
