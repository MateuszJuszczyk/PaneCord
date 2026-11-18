import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

/// A mock account whose soundboard calls fail on demand and count how often a create was
/// reached, so a client-side rejection is distinguishable from a failed call.
private actor SoundboardFailingService: DiscordClientService {
    private let base = MockDiscordClient()
    private var failing = true
    private(set) var creates = 0

    func setFailing(_ value: Bool) { failing = value }

    func currentUser() async throws -> User { try await base.currentUser() }
    func guilds() async throws -> [GuildNode] { try await base.guilds() }
    func channels(guild: Snowflake) async throws -> [Channel] { try await base.channels(guild: guild) }
    func privateChannels() async throws -> [PrivateChannel] { try await base.privateChannels() }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        try await base.messages(channel: channel, before: before, limit: limit)
    }
    func members(guild: Snowflake) async throws -> [Member] { try await base.members(guild: guild) }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        try await base.sendMessage(channel: channel, draft: draft)
    }
    func defaultSoundboardSounds() async throws -> [SoundboardSound] {
        if failing { throw DiscordServiceError.sendFailed("soundboard unavailable") }
        return try await base.defaultSoundboardSounds()
    }
    func guildSoundboardSounds(guild: Snowflake) async throws -> [SoundboardSound] {
        if failing { throw DiscordServiceError.sendFailed("soundboard unavailable") }
        return try await base.guildSoundboardSounds(guild: guild)
    }
    func createGuildSoundboardSound(guild: Snowflake, name: String, sound: String, volume: Double?, emojiName: String?) async throws -> SoundboardSound {
        creates += 1
        if failing { throw DiscordServiceError.sendFailed("soundboard unavailable") }
        return try await base.createGuildSoundboardSound(guild: guild, name: name, sound: sound,
                                                         volume: volume, emojiName: emojiName)
    }
    func modifyGuildSoundboardSound(guild: Snowflake, sound: Snowflake, name: String?, volume: Double?, emojiName: String?) async throws -> SoundboardSound {
        if failing { throw DiscordServiceError.sendFailed("soundboard unavailable") }
        return try await base.modifyGuildSoundboardSound(guild: guild, sound: sound, name: name,
                                                         volume: volume, emojiName: emojiName)
    }
    func deleteGuildSoundboardSound(guild: Snowflake, sound: Snowflake) async throws {
        if failing { throw DiscordServiceError.sendFailed("soundboard unavailable") }
        try await base.deleteGuildSoundboardSound(guild: guild, sound: sound)
    }
    func sendSoundboardSound(channel: Snowflake, sound: Snowflake) async throws {
        if failing { throw DiscordServiceError.sendFailed("soundboard unavailable") }
        try await base.sendSoundboardSound(channel: channel, sound: sound)
    }
}

/// Implements only the required surface, so the soundboard methods fall back to the
/// protocol defaults.
private struct BareSoundboardService: DiscordClientService {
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

@MainActor @Suite struct SoundboardTests {
    private func firstGuild(_ service: any DiscordClientService) async throws -> Snowflake {
        try #require(try await service.guilds().flatMap(\.allGuilds).first).id
    }

    private func firstChannel(_ mock: MockDiscordClient, guild: Snowflake) async throws -> Snowflake {
        try #require(try await mock.channels(guild: guild).first).id
    }

    /// Writes `bytes` to a temporary file with `pathExtension` and returns its URL.
    private func fixture(_ bytes: Data, _ pathExtension: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("fixture").appendingPathExtension(pathExtension)
        try bytes.write(to: url)
        return url
    }

    /// The upload sequence the sheet runs: validate the file, then hand the data URI to the
    /// model. A rejected file never reaches the service.
    private func upload(_ url: URL, name: String, model: AppModel, guild: Snowflake) async throws {
        let sound = try SoundboardUpload.dataURI(for: url)
        await model.createSoundboardSound(guild, name: name, sound: sound, volume: nil, emojiName: nil)
    }

    @Test func mockSeedsDefaultsAndGuildSounds() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)

        let defaults = try await mock.defaultSoundboardSounds()
        #expect(defaults.count == 4)
        #expect(defaults.allSatisfy { $0.isDefault })
        #expect(defaults.allSatisfy { $0.guildID == nil })
        #expect(defaults.allSatisfy { $0.available })
        #expect(Set(defaults.map(\.id)).count == defaults.count, "the seeded defaults use distinct ids")

        let guildSounds = try await mock.guildSoundboardSounds(guild: guild)
        #expect(guildSounds.count == 4)
        #expect(guildSounds.allSatisfy { $0.guildID == guild })
        #expect(guildSounds.allSatisfy { !$0.isDefault })
        #expect(guildSounds.filter { !$0.available }.count == 1, "one seeded sound is unavailable")
        #expect(guildSounds.contains { $0.volume != 1 }, "the seeded sounds carry a volume")
        #expect(Set(guildSounds.map(\.id)).count == guildSounds.count)
        #expect(Set(guildSounds.map(\.id)).isDisjoint(with: Set(defaults.map(\.id))))
    }

    @Test func mockRoundTripsCreateEditAndDelete() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let seeded = try await mock.guildSoundboardSounds(guild: guild)

        let created = try await mock.createGuildSoundboardSound(
            guild: guild, name: "Airhorn", sound: "data:audio/mpeg;base64,AAAA", volume: 0.5, emojiName: "📢")
        #expect(created.name == "Airhorn")
        #expect(created.volume == 0.5)
        #expect(created.emojiName == "📢")
        #expect(created.guildID == guild)
        #expect(created.available)
        let afterCreate = try await mock.guildSoundboardSounds(guild: guild)
        #expect(afterCreate.contains { $0.id == created.id })
        #expect(afterCreate.count == seeded.count + 1)

        let edited = try await mock.modifyGuildSoundboardSound(
            guild: guild, sound: created.id, name: "Big Airhorn", volume: 0.25, emojiName: "🎺")
        #expect(edited.id == created.id)
        #expect(edited.name == "Big Airhorn")
        #expect(edited.volume == 0.25)
        #expect(edited.emojiName == "🎺")
        let afterEdit = try await mock.guildSoundboardSounds(guild: guild)
        #expect(afterEdit.first { $0.id == created.id }?.name == "Big Airhorn")
        #expect(afterEdit.first { $0.id == created.id }?.volume == 0.25)

        try await mock.deleteGuildSoundboardSound(guild: guild, sound: created.id)
        let afterDelete = try await mock.guildSoundboardSounds(guild: guild)
        #expect(afterDelete.contains { $0.id == created.id } == false)
        #expect(afterDelete.count == seeded.count)
    }

    @Test func mockRecordsTheLastPlayedSound() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let channel = try await firstChannel(mock, guild: guild)
        let sound = try #require(try await mock.guildSoundboardSounds(guild: guild).first { $0.available })

        try await mock.sendSoundboardSound(channel: channel, sound: sound.id)
        let played = await mock.lastPlayedSound
        #expect(played?.sound == sound.id)
        #expect(played?.channel == channel)

        let fallback = try #require(try await mock.defaultSoundboardSounds().first)
        try await mock.sendSoundboardSound(channel: channel, sound: fallback.id)
        #expect(await mock.lastPlayedSound?.sound == fallback.id)
    }

    @Test func playingAnUnavailableSoundIsRejected() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let channel = try await firstChannel(mock, guild: guild)
        let unavailable = try #require(try await mock.guildSoundboardSounds(guild: guild).first { !$0.available })

        await #expect(throws: DiscordServiceError.sendFailed("That sound is unavailable.")) {
            try await mock.sendSoundboardSound(channel: channel, sound: unavailable.id)
        }
        #expect(await mock.lastPlayedSound == nil, "a rejected play records nothing")
    }

    @Test func unknownSoundAndChannelAreRejected() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let channel = try await firstChannel(mock, guild: guild)

        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.sendSoundboardSound(channel: channel, sound: 999_999)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.sendSoundboardSound(channel: 999_999, sound: 1)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyGuildSoundboardSound(guild: guild, sound: 999_999, name: "x",
                                                          volume: nil, emojiName: nil)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.deleteGuildSoundboardSound(guild: guild, sound: 999_999)
        }
    }

    @Test func zeroIdsAreRejected() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let sound = try #require(try await mock.guildSoundboardSounds(guild: guild).first)

        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.guildSoundboardSounds(guild: 0)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.createGuildSoundboardSound(guild: 0, name: "x", sound: "data:audio/mpeg;base64,AA",
                                                          volume: nil, emojiName: nil)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.modifyGuildSoundboardSound(guild: guild, sound: 0, name: "x", volume: nil, emojiName: nil)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.deleteGuildSoundboardSound(guild: guild, sound: 0)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.sendSoundboardSound(channel: 0, sound: sound.id)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.sendSoundboardSound(channel: 1, sound: 0)
        }
    }

    @Test func nameLengthLimitIsEnforced() {
        #expect(SoundboardSound.validationFailure(name: "a") == .nameTooShort)
        #expect(SoundboardSound.validationFailure(name: "   ") == .nameTooShort)
        #expect(SoundboardSound.validationFailure(name: "ab") == nil)
        #expect(SoundboardSound.validationFailure(name: String(repeating: "a", count: 32)) == nil)
        #expect(SoundboardSound.validationFailure(name: String(repeating: "a", count: 33)) == .nameTooLong)
        #expect(SoundboardSound.validationFailure(name: "bell\u{0007}") == .controlCharacter)
        #expect(SoundboardSound.Limits.nameLength == 2...32)
    }

    @Test func oversizedAndUnsupportedFilesAreRejectedBeforeAnyCall() async throws {
        let service = SoundboardFailingService()
        await service.setFailing(false)
        let guild = try await firstGuild(service)
        let model = AppModel(service: service, persistsAppearance: false)

        let oversized = try fixture(Data(repeating: 7, count: SoundboardUpload.maxBytes + 1), "mp3")
        defer { try? FileManager.default.removeItem(at: oversized.deletingLastPathComponent()) }
        await #expect(throws: SoundboardUpload.Failure.tooLarge) {
            try await upload(oversized, name: "big", model: model, guild: guild)
        }

        let unsupported = try fixture(Data(repeating: 7, count: 16), "wav")
        defer { try? FileManager.default.removeItem(at: unsupported.deletingLastPathComponent()) }
        await #expect(throws: SoundboardUpload.Failure.unsupportedType) {
            try await upload(unsupported, name: "wave", model: model, guild: guild)
        }

        #expect(await service.creates == 0, "a rejected file never reaches the service")
    }

    @Test func acceptedFileBecomesAnAudioDataURI() throws {
        let bytes = Data([0x49, 0x44, 0x33])
        #expect(try SoundboardUpload.dataURI(bytes: bytes, pathExtension: "mp3")
                == "data:audio/mpeg;base64,\(bytes.base64EncodedString())")
        #expect(try SoundboardUpload.dataURI(bytes: bytes, pathExtension: "OGG")
                == "data:audio/ogg;base64,\(bytes.base64EncodedString())")
        #expect(SoundboardUpload.mimeType("wav") == nil)
        #expect(SoundboardUpload.maxBytes == 512 * 1024)
    }

    @Test func modelCachesTheSoundboardAndFoldsMutationsIn() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let model = AppModel(service: mock, persistsAppearance: false)

        await model.loadSoundboard(guild: guild)
        #expect(model.soundboardError == nil)
        #expect(model.defaultSoundboardSounds.count == 4)
        let seeded = try #require(model.soundboardSoundsByGuild[guild])
        #expect(seeded.count == 4)

        await model.createSoundboardSound(guild, name: "Airhorn", sound: "data:audio/mpeg;base64,AAAA",
                                          volume: 0.5, emojiName: "📢")
        #expect(model.soundboardError == nil)
        #expect(model.soundboardSoundsByGuild[guild]?.count == seeded.count + 1)
        let created = try #require(model.soundboardSoundsByGuild[guild]?.last)
        #expect(created.name == "Airhorn")
        #expect(created.volume == 0.5)

        await model.modifySoundboardSound(guild, sound: created.id, name: "Big Airhorn", volume: 0.25, emojiName: nil)
        #expect(model.soundboardError == nil)
        #expect(model.soundboardSoundsByGuild[guild]?.first { $0.id == created.id }?.name == "Big Airhorn")
        #expect(model.soundboardSoundsByGuild[guild]?.first { $0.id == created.id }?.volume == 0.25)

        await model.deleteSoundboardSound(guild, sound: created.id)
        #expect(model.soundboardError == nil)
        #expect(model.soundboardSoundsByGuild[guild]?.contains { $0.id == created.id } == false)
        #expect(model.soundboardSoundsByGuild[guild]?.count == seeded.count)
    }

    @Test func modelSurfacesAnErrorAndClearsItOnTheNextSuccess() async throws {
        let service = SoundboardFailingService()
        let guild = try await firstGuild(service)
        let model = AppModel(service: service, persistsAppearance: false)

        await model.loadSoundboard(guild: guild)
        #expect(model.soundboardError != nil)
        #expect(model.soundboardSoundsByGuild[guild] == nil, "a failed load caches nothing")

        await service.setFailing(false)
        await model.loadSoundboard(guild: guild)
        #expect(model.soundboardError == nil)
        let sound = try #require(model.soundboardSoundsByGuild[guild]?.first)

        await service.setFailing(true)
        await model.modifySoundboardSound(guild, sound: sound.id, name: "Renamed", volume: nil, emojiName: nil)
        #expect(model.soundboardError != nil)
        #expect(model.soundboardSoundsByGuild[guild]?.first { $0.id == sound.id }?.name == sound.name,
                "a failed call changes nothing")

        await service.setFailing(false)
        await model.modifySoundboardSound(guild, sound: sound.id, name: "Renamed", volume: nil, emojiName: nil)
        #expect(model.soundboardError == nil)
        #expect(model.soundboardSoundsByGuild[guild]?.first { $0.id == sound.id }?.name == "Renamed")
    }

    @Test func modelRejectsAnInvalidNameBeforeAnyCall() async throws {
        let service = SoundboardFailingService()
        await service.setFailing(false)
        let guild = try await firstGuild(service)
        let model = AppModel(service: service, persistsAppearance: false)
        await model.loadSoundboard(guild: guild)
        let sound = try #require(model.soundboardSoundsByGuild[guild]?.first)

        await model.createSoundboardSound(guild, name: "a", sound: "data:audio/mpeg;base64,AAAA",
                                          volume: nil, emojiName: nil)
        #expect(model.soundboardError == SoundboardSound.ValidationFailure.nameTooShort.message)
        await model.modifySoundboardSound(guild, sound: sound.id, name: String(repeating: "a", count: 33),
                                          volume: nil, emojiName: nil)
        #expect(model.soundboardError == SoundboardSound.ValidationFailure.nameTooLong.message)
        #expect(await service.creates == 0, "a rejected name never reaches the service")
    }

    @Test func modelRejectsAZeroIdAndAnEmptyModify() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let model = AppModel(service: mock, persistsAppearance: false)

        await model.loadSoundboard(guild: 0)
        #expect(model.soundboardError != nil)
        await model.createSoundboardSound(0, name: "Airhorn", sound: "data:audio/mpeg;base64,AA",
                                          volume: nil, emojiName: nil)
        #expect(model.soundboardError != nil)
        await model.deleteSoundboardSound(guild, sound: 0)
        #expect(model.soundboardError != nil)
        await model.playSoundboardSound(0, sound: 1)
        #expect(model.soundboardError != nil)

        await model.loadSoundboard(guild: guild)
        #expect(model.soundboardError == nil)
        let sound = try #require(model.soundboardSoundsByGuild[guild]?.first)
        await model.modifySoundboardSound(guild, sound: sound.id, name: nil, volume: nil, emojiName: nil)
        #expect(model.soundboardError != nil, "a modify with no field is refused")
    }

    @Test func modelPlaysThroughTheService() async throws {
        let mock = MockDiscordClient()
        let guild = try await firstGuild(mock)
        let channel = try await firstChannel(mock, guild: guild)
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.loadSoundboard(guild: guild)
        let sound = try #require(model.soundboardSoundsByGuild[guild]?.first { $0.available })

        await model.playSoundboardSound(channel, sound: sound.id)
        #expect(model.soundboardError == nil)
        #expect(await mock.lastPlayedSound?.sound == sound.id)
    }

    @Test func unimplementedServiceThrowsInsteadOfSucceeding() async {
        let service = BareSoundboardService()
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.defaultSoundboardSounds()
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.guildSoundboardSounds(guild: 1)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.createGuildSoundboardSound(guild: 1, name: "x", sound: "data:audio/mpeg;base64,AA",
                                                             volume: nil, emojiName: nil)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.modifyGuildSoundboardSound(guild: 1, sound: 2, name: "x", volume: nil, emojiName: nil)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            try await service.deleteGuildSoundboardSound(guild: 1, sound: 2)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            try await service.sendSoundboardSound(channel: 1, sound: 2)
        }
    }

    @Test func coreProjectionCarriesTheGuildVolumeAndEmoji() {
        let view = SoundboardSoundView(id: 5, guildId: 9, name: "Airhorn", volume: 0.5,
                                       emojiId: nil, emojiName: "📢", available: true, userId: nil)
        let sound = CoreDiscordClient.soundboardSound(view)
        #expect(sound.id == 5)
        #expect(sound.guildID == 9)
        #expect(sound.name == "Airhorn")
        #expect(sound.volume == 0.5)
        #expect(sound.emojiName == "📢")
        #expect(sound.available)
        #expect(sound.isDefault == false)

        let bare = CoreDiscordClient.soundboardSound(
            SoundboardSoundView(id: 6, guildId: nil, name: "Drum", volume: nil,
                                emojiId: nil, emojiName: nil, available: false, userId: nil))
        #expect(bare.isDefault, "a sound with no guild is one of Discord's defaults")
        #expect(bare.volume == 1, "a missing volume plays at full volume")
        #expect(bare.emojiName == nil)
        #expect(bare.available == false)
    }
}
