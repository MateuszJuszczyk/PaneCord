import Foundation
import Testing
@testable import PaneCordKit

/// The rail layout is edited as a value, so every operation is checked without a service.
@Suite("Guild folders")
struct GuildFolderLayoutTests {
    private func layout(_ entries: [GuildFolderEntry]) -> GuildFolderLayout {
        GuildFolderLayout(folders: entries, version: 7)
    }

    @Test func movingIntoANewFolderCreatesItWhereTheServerWas() {
        var value = layout([
            GuildFolderEntry(guildIDs: [1]),
            GuildFolderEntry(guildIDs: [2]),
            GuildFolderEntry(guildIDs: [3]),
        ])
        let created = value.move(guild: 2, into: nil)
        #expect(created == 1)
        #expect(value.folders == [
            GuildFolderEntry(guildIDs: [1]),
            GuildFolderEntry(id: 1, guildIDs: [2]),
            GuildFolderEntry(guildIDs: [3]),
        ])
        #expect(value.guildIDs == [1, 2, 3])
    }

    @Test func movingIntoAnExistingFolderAppendsAndDropsTheEmptyEntry() {
        var value = layout([
            GuildFolderEntry(id: 4, guildIDs: [1]),
            GuildFolderEntry(guildIDs: [2]),
        ])
        let moved = value.move(guild: 2, into: 4)
        #expect(moved == 4)
        #expect(value.folders == [GuildFolderEntry(id: 4, guildIDs: [1, 2])])
    }

    @Test func movingIntoTheFolderItIsAlreadyInChangesNothing() {
        var value = layout([GuildFolderEntry(id: 4, guildIDs: [1, 2])])
        let before = value
        let moved = value.move(guild: 1, into: 4)
        #expect(moved == 4)
        #expect(value == before)
    }

    @Test func movingAnUnknownServerIsRefused() {
        var value = layout([GuildFolderEntry(guildIDs: [1])])
        let before = value
        let moved = value.move(guild: 9, into: nil)
        #expect(moved == nil)
        #expect(value == before)
    }

    @Test func removingLeavesTheServerStandaloneInPlace() {
        var value = layout([
            GuildFolderEntry(guildIDs: [1]),
            GuildFolderEntry(id: 4, guildIDs: [2, 3]),
        ])
        let removed = value.remove(guild: 2)
        #expect(removed)
        #expect(value.folders == [
            GuildFolderEntry(guildIDs: [1]),
            GuildFolderEntry(guildIDs: [2]),
            GuildFolderEntry(id: 4, guildIDs: [3]),
        ])
    }

    @Test func removingTheLastServerDissolvesTheFolder() {
        var value = layout([GuildFolderEntry(id: 4, guildIDs: [2])])
        let removed = value.remove(guild: 2)
        #expect(removed)
        #expect(value.folders == [GuildFolderEntry(guildIDs: [2])])
    }

    @Test func removingAStandaloneServerIsRefused() {
        var value = layout([GuildFolderEntry(guildIDs: [1])])
        let before = value
        let removed = value.remove(guild: 1)
        #expect(!removed)
        #expect(value == before)
    }

    @Test func creatingAFolderGathersServersFromDifferentFolders() {
        var value = layout([
            GuildFolderEntry(id: 4, guildIDs: [1]),
            GuildFolderEntry(guildIDs: [2]),
            GuildFolderEntry(id: 5, guildIDs: [3]),
        ])
        let created = value.createFolder(name: "Work", guilds: [1, 3], color: 0x0058_65f2)
        #expect(created == 6)
        #expect(value.folders == [
            GuildFolderEntry(id: 6, guildIDs: [1, 3], name: "Work", color: 0x0058_65f2),
            GuildFolderEntry(guildIDs: [2]),
        ])
    }

    @Test func creatingAFolderFromUnknownServersIsRefused() {
        var value = layout([GuildFolderEntry(guildIDs: [1])])
        let before = value
        let created = value.createFolder(name: "Work", guilds: [9])
        #expect(created == nil)
        #expect(value == before)
    }

    @Test func dissolvingLeavesEveryServerStandalone() {
        var value = layout([
            GuildFolderEntry(guildIDs: [1]),
            GuildFolderEntry(id: 4, guildIDs: [2, 3], name: "Work"),
        ])
        let dissolved = value.dissolve(folder: 4)
        #expect(dissolved)
        #expect(value.folders == [
            GuildFolderEntry(guildIDs: [1]),
            GuildFolderEntry(guildIDs: [2]),
            GuildFolderEntry(guildIDs: [3]),
        ])
    }

    @Test func renamingAndRecolouringTouchOnlyThatFolder() {
        var value = layout([
            GuildFolderEntry(id: 4, guildIDs: [1], name: "Old"),
            GuildFolderEntry(id: 5, guildIDs: [2], name: "Other"),
        ])
        let renamed = value.rename(folder: 4, to: "New")
        #expect(renamed)
        let recoloured = value.recolor(folder: 4, to: 0x00ed_4245)
        #expect(recoloured)
        #expect(value.folders[0].name == "New")
        #expect(value.folders[0].color == 0x00ed_4245)
        #expect(value.folders[1].name == "Other")
        #expect(value.folders[1].color == nil)
        let missingRename = value.rename(folder: 9, to: "Nope")
        #expect(!missingRename)
        let missingRecolour = value.recolor(folder: 9, to: nil)
        #expect(!missingRecolour)
    }

    @Test func recolouringToNilClearsTheColour() {
        var value = layout([GuildFolderEntry(id: 4, guildIDs: [1], color: 0x0058_65f2)])
        let cleared = value.recolor(folder: 4, to: nil)
        #expect(cleared)
        #expect(value.folders[0].color == nil)
    }

    @Test func movingAnEntryReordersTheRail() {
        var value = layout([
            GuildFolderEntry(guildIDs: [1]),
            GuildFolderEntry(guildIDs: [2]),
            GuildFolderEntry(guildIDs: [3]),
        ])
        let reordered = value.moveEntry(key: "server-3", to: 0)
        #expect(reordered)
        #expect(value.guildIDs == [3, 1, 2])
    }

    @Test func movingAnEntryRejectsAnUnknownKeyOrIndex() {
        var value = layout([GuildFolderEntry(guildIDs: [1]), GuildFolderEntry(guildIDs: [2])])
        let before = value
        let unknownKey = value.moveEntry(key: "server-9", to: 0)
        #expect(!unknownKey)
        let badIndex = value.moveEntry(key: "server-1", to: 5)
        #expect(!badIndex)
        let sameIndex = value.moveEntry(key: "server-1", to: 0)
        #expect(!sameIndex)
        #expect(value == before)
    }

    @Test func aNewFolderIdAvoidsTheTakenOnes() {
        let value = layout([
            GuildFolderEntry(id: 3, guildIDs: [1]),
            GuildFolderEntry(id: 9, guildIDs: [2]),
        ])
        #expect(value.nextFolderID == 10)
        #expect(GuildFolderLayout().nextFolderID == 1)
    }

    @Test func aFolderKeyIsStableAndDistinctFromAServerKey() {
        #expect(GuildFolderEntry(id: 4, guildIDs: [1]).key == "folder-4")
        #expect(GuildFolderEntry(guildIDs: [1]).key == "server-1")
    }

    @Test func aRailNodeNamesItsLayoutEntry() {
        let guild = Guild(id: 7, name: "Seven", iconHue: 0)
        #expect(GuildNode.guild(guild).folderKey == "server-7")
        #expect(GuildNode.folder(GuildFolder(id: 4, name: "Work", hue: 0, guilds: [guild])).folderKey == "folder-4")
    }

    @Test func theEditorPaletteNamesEverySwatch() {
        #expect(GuildFolderEditorRequest.palette.count == 8)
        let keys = Set(GuildFolderEditorRequest.palette.map(GuildFolderEditorRequest.colorKey))
        #expect(keys.count == 8)
        #expect(keys.allSatisfy { LocalizedString.string($0) != $0 })
    }
}

@MainActor
@Suite("Guild folder model")
struct GuildFolderModelTests {
    private func bootstrapped(_ mock: MockDiscordClient) async -> AppModel {
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        return model
    }

    @Test func theRailStartsFromTheSeededOrder() async throws {
        let mock = MockDiscordClient()
        let model = await bootstrapped(mock)
        let layout = try #require(model.folderLayout)
        #expect(layout.folders.count == model.guildNodes.count)
        #expect(layout.folders.allSatisfy { !$0.isFolder })
        #expect(model.folderError == nil)
    }

    @Test func creatingAFolderRebuildsTheRailAndSaves() async throws {
        let mock = MockDiscordClient()
        let model = await bootstrapped(mock)
        let guilds = model.allGuilds.map(\.id)
        try #require(guilds.count >= 2)

        await model.createGuildFolder(name: "Work", guilds: [guilds[0], guilds[1]], color: 0x0058_65f2)

        #expect(model.folderError == nil)
        let layout = try #require(model.folderLayout)
        let folder = try #require(layout.folders.first { $0.isFolder })
        #expect(folder.name == "Work")
        #expect(folder.color == 0x0058_65f2)
        #expect(folder.guildIDs == [guilds[0], guilds[1]])
        // The rail draws the folder, and every server is still reachable.
        #expect(model.guildNodes.contains { if case .folder = $0 { true } else { false } })
        #expect(Set(model.allGuilds.map(\.id)) == Set(guilds))
        #expect(await mock.savedFolderLayouts.count == 1)
    }

    @Test func dissolvingAFolderPutsItsServersBackInTheRail() async throws {
        let mock = MockDiscordClient()
        let model = await bootstrapped(mock)
        let guilds = model.allGuilds.map(\.id)
        try #require(guilds.count >= 2)
        await model.createGuildFolder(name: "Work", guilds: [guilds[0], guilds[1]], color: nil)
        let folder = try #require(model.folderLayout?.folders.first { $0.isFolder })
        let id = try #require(folder.id)

        await model.dissolveGuildFolder(id)

        #expect(model.folderError == nil)
        #expect(model.folderLayout?.folders.contains(where: \.isFolder) == false)
        #expect(Set(model.allGuilds.map(\.id)) == Set(guilds))
    }

    @Test func movingAServerIntoAFolderAndBackOutKeepsEveryServer() async throws {
        let mock = MockDiscordClient()
        let model = await bootstrapped(mock)
        let guilds = model.allGuilds.map(\.id)
        try #require(guilds.count >= 3)
        await model.createGuildFolder(name: "Work", guilds: [guilds[0]], color: nil)
        let folder = try #require(model.folderLayout?.folders.first { $0.isFolder })
        let id = try #require(folder.id)

        await model.moveGuild(guilds[1], intoFolder: id)
        #expect(model.folderLayout?.folder(holding: guilds[1])?.id == id)

        await model.removeGuildFromFolder(guilds[1])
        #expect(model.folderLayout?.folder(holding: guilds[1])?.isFolder == false)
        #expect(Set(model.allGuilds.map(\.id)) == Set(guilds))
    }

    @Test func aRefusedSaveRestoresTheLayoutTheRailHad() async throws {
        let mock = MockDiscordClient()
        let model = await bootstrapped(mock)
        let guilds = model.allGuilds.map(\.id)
        try #require(guilds.count >= 2)
        let before = try #require(model.folderLayout)

        // Another device rearranges the folders, so this save is built on a base the
        // server no longer has. The edit must not stick.
        _ = try await mock.saveGuildFolders(
            base: before,
            folders: [GuildFolderEntry(id: 1, guildIDs: [guilds[0], guilds[1]], name: "Elsewhere")])
        var stale = before
        stale.createFolder(name: "Work", guilds: [guilds[0]])
        await model.saveGuildFolders(stale)

        #expect(model.folderError != nil)
        #expect(model.folderLayout == before)
        #expect(await mock.savedFolderLayouts.count == 1)
    }

    @Test func aRailEditBuildsOnWhatAnotherDeviceSaved() async throws {
        let mock = MockDiscordClient()
        let model = await bootstrapped(mock)
        let guilds = model.allGuilds.map(\.id)
        try #require(guilds.count >= 3)
        _ = try await mock.saveGuildFolders(
            base: try #require(model.folderLayout),
            folders: [GuildFolderEntry(id: 1, guildIDs: [guilds[0], guilds[1]], name: "Elsewhere")])

        await model.createGuildFolder(name: "Work", guilds: [guilds[2]], color: nil)

        #expect(model.folderError == nil)
        #expect(model.folderLayout?.folders.compactMap(\.name) == ["Elsewhere", "Work"])
    }

    @Test func theEditorCommitsANewFolderAndCloses() async throws {
        let mock = MockDiscordClient()
        let model = await bootstrapped(mock)
        let guilds = model.allGuilds.map(\.id)
        try #require(!guilds.isEmpty)

        model.presentFolderEditor(GuildFolderEditorRequest(mode: .create(guilds: [guilds[0]]), name: "  Work  "))
        #expect(model.folderEditor != nil)
        let request = try #require(model.folderEditor)
        await model.commitFolderEditor(request)

        #expect(model.folderEditor == nil)
        let folder = try #require(model.folderLayout?.folders.first { $0.isFolder })
        #expect(folder.name == "Work")
    }

    @Test func theEditorRenamesAndRecoloursAnExistingFolder() async throws {
        let mock = MockDiscordClient()
        let model = await bootstrapped(mock)
        let guilds = model.allGuilds.map(\.id)
        try #require(!guilds.isEmpty)
        await model.createGuildFolder(name: "Work", guilds: [guilds[0]], color: nil)
        let id = try #require(model.folderLayout?.folders.first { $0.isFolder }?.id)

        await model.commitFolderEditor(GuildFolderEditorRequest(mode: .edit(folder: id), name: "Home", color: 0x003b_a55d))

        let folder = try #require(model.folderLayout?.folders.first { $0.id == id })
        #expect(folder.name == "Home")
        #expect(folder.color == 0x003b_a55d)
    }

    @Test func reorderingTheRailSavesTheNewOrder() async throws {
        let mock = MockDiscordClient()
        let model = await bootstrapped(mock)
        let guilds = model.allGuilds.map(\.id)
        try #require(guilds.count >= 3)
        let last = try #require(model.guildNodes.last)

        await model.moveGuildEntry(key: last.folderKey, to: 0)

        #expect(model.folderError == nil)
        #expect(model.guildNodes.first?.folderKey == last.folderKey)
        #expect(Set(model.allGuilds.map(\.id)) == Set(guilds))
        #expect(await mock.savedFolderLayouts.count == 1)
    }

    @Test func aBareServiceLeavesTheRailOnTheAccountOrder() async throws {
        let model = AppModel(service: BareFolderService(), persistsAppearance: false)
        await model.loadGuildFolders()
        #expect(model.folderLayout == nil)
        #expect(model.folderError != nil)
    }
}

/// Implements only the required surface, so the folder methods fall back to the protocol
/// defaults and the failure path is reachable.
private struct BareFolderService: DiscordClientService {
    func currentUser() async throws -> User { User(id: 1, username: "bare", displayName: "Bare", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        throw DiscordServiceError.sendFailed("no transport")
    }
}
