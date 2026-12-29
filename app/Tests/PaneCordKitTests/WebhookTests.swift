import AppKit
import SwiftUI
import Foundation
import Testing
@testable import PaneCordKit

/// A mock account whose webhook calls fail on demand, so the error path is reachable.
private actor WebhookFailingService: DiscordClientService {
    private let base = MockDiscordClient()
    private var failing = true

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
    func channelWebhooks(channel: Snowflake) async throws -> [Webhook] {
        if failing { throw DiscordServiceError.sendFailed("webhooks unavailable") }
        return try await base.channelWebhooks(channel: channel)
    }
    func createChannelWebhook(channel: Snowflake, name: String, avatar: String?) async throws -> Webhook {
        if failing { throw DiscordServiceError.sendFailed("webhooks unavailable") }
        return try await base.createChannelWebhook(channel: channel, name: name, avatar: avatar)
    }
    func deleteWebhook(_ webhook: Snowflake) async throws {
        if failing { throw DiscordServiceError.sendFailed("webhooks unavailable") }
        try await base.deleteWebhook(webhook)
    }
}

/// Counts creates so a rejected name can be shown never to reach the service.
private actor CountingWebhookService: DiscordClientService {
    private let base = MockDiscordClient()
    private(set) var creates = 0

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
    func channelWebhooks(channel: Snowflake) async throws -> [Webhook] {
        try await base.channelWebhooks(channel: channel)
    }
    func createChannelWebhook(channel: Snowflake, name: String, avatar: String?) async throws -> Webhook {
        creates += 1
        return try await base.createChannelWebhook(channel: channel, name: name, avatar: avatar)
    }
    func deleteWebhook(_ webhook: Snowflake) async throws {
        try await base.deleteWebhook(webhook)
    }
}

/// Implements only the required surface, so the webhook methods fall back to the protocol defaults.
private struct BareService: DiscordClientService {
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

@MainActor @Suite struct WebhookTests {
    /// The channel the mock seeds its webhooks on: the first text channel of the first guild.
    private func firstTextChannel(_ service: any DiscordClientService) async throws -> Channel {
        let guild = try #require(try await service.guilds().flatMap(\.allGuilds).first).id
        return try #require(try await service.channels(guild: guild).first { $0.kind == .text })
    }

    @Test func mockSeedsTwoWebhooksOnTheFirstTextChannel() async throws {
        let mock = MockDiscordClient()
        let channel = try await firstTextChannel(mock)
        let webhooks = try await mock.channelWebhooks(channel: channel.id)

        #expect(webhooks.count == 2)
        #expect(webhooks.allSatisfy { $0.channelID == channel.id })
        #expect(webhooks.allSatisfy { $0.token?.isEmpty == false })
        #expect(webhooks.allSatisfy { $0.owner != nil })
        #expect(Set(webhooks.map(\.id)).count == 2)
    }

    @Test func mockRoundTripsCreateAndDelete() async throws {
        let mock = MockDiscordClient()
        let channel = try await firstTextChannel(mock)
        let seeded = try await mock.channelWebhooks(channel: channel.id)

        let created = try await mock.createChannelWebhook(channel: channel.id, name: "Deploy bot", avatar: nil)
        #expect(created.name == "Deploy bot")
        #expect(created.channelID == channel.id)
        #expect(created.token?.isEmpty == false)
        let afterCreate = try await mock.channelWebhooks(channel: channel.id)
        #expect(afterCreate.count == seeded.count + 1)
        #expect(afterCreate.contains { $0.id == created.id })

        try await mock.deleteWebhook(created.id)
        let afterDelete = try await mock.channelWebhooks(channel: channel.id)
        #expect(afterDelete.count == seeded.count)
        #expect(afterDelete.contains { $0.id == created.id } == false)
    }

    @Test func unknownChannelAndWebhookAreRejected() async throws {
        let mock = MockDiscordClient()
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.channelWebhooks(channel: 0)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.createChannelWebhook(channel: 0, name: "x", avatar: nil)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.deleteWebhook(0)
        }
    }

    @Test func createAppendsExactlyOneRow() async throws {
        let mock = MockDiscordClient()
        let channel = try await firstTextChannel(mock)
        let model = AppModel(service: mock, persistsAppearance: false)

        await model.loadWebhooks(channel: channel.id)
        #expect(model.webhookError == nil)
        let before = try #require(model.webhooksByChannel[channel.id])

        await model.createWebhook(channel: channel.id, name: "Deploy bot", avatar: nil)
        #expect(model.webhookError == nil)
        let after = try #require(model.webhooksByChannel[channel.id])
        #expect(after.count == before.count + 1)
        #expect(after.last?.name == "Deploy bot")
        #expect(after.dropLast() == before[...], "the existing rows are untouched")
    }

    @Test func deleteRemovesExactlyOneRow() async throws {
        let mock = MockDiscordClient()
        let channel = try await firstTextChannel(mock)
        let model = AppModel(service: mock, persistsAppearance: false)

        await model.loadWebhooks(channel: channel.id)
        let before = try #require(model.webhooksByChannel[channel.id])
        let target = try #require(before.first)

        await model.deleteWebhook(target.id, channel: channel.id)
        #expect(model.webhookError == nil)
        let after = try #require(model.webhooksByChannel[channel.id])
        #expect(after.count == before.count - 1)
        #expect(after.contains { $0.id == target.id } == false)
        #expect(after == before.filter { $0.id != target.id })
    }

    @Test func emptyNameIsRejectedBeforeAnyCall() async throws {
        let service = CountingWebhookService()
        let channel = try await firstTextChannel(service)

        #expect(throws: WebhookDraft.Failure.nameEmpty) {
            try WebhookDraft.validate(name: "   ")
        }
        #expect(throws: WebhookDraft.Failure.nameTooLong) {
            try WebhookDraft.validate(name: String(repeating: "n", count: WebhookDraft.maxNameLength + 1))
        }
        #expect(await service.creates == 0, "a rejected name never reaches the service")

        let model = AppModel(service: service, persistsAppearance: false)
        await model.createWebhook(channel: channel.id, name: "", avatar: nil)
        #expect(model.webhookError != nil)
        #expect(await service.creates == 0, "the model rejects an empty name too")
    }

    @Test func serviceFailureSurfacesThroughTheErrorProperty() async throws {
        let service = WebhookFailingService()
        let channel = try await firstTextChannel(service)
        let model = AppModel(service: service, persistsAppearance: false)

        await model.loadWebhooks(channel: channel.id)
        #expect(model.webhookError != nil)
        #expect(model.webhooksByChannel[channel.id] == nil, "a failed load caches nothing")

        await service.setFailing(false)
        await model.loadWebhooks(channel: channel.id)
        #expect(model.webhookError == nil)
        let seeded = try #require(model.webhooksByChannel[channel.id])
        #expect(seeded.count == 2)

        await service.setFailing(true)
        await model.createWebhook(channel: channel.id, name: "Deploy bot", avatar: nil)
        #expect(model.webhookError != nil)
        #expect(model.webhooksByChannel[channel.id]?.count == seeded.count, "a failed create changes nothing")

        await model.deleteWebhook(seeded[0].id, channel: channel.id)
        #expect(model.webhookError != nil)
        #expect(model.webhooksByChannel[channel.id]?.count == seeded.count, "a failed delete changes nothing")

        await service.setFailing(false)
        await model.deleteWebhook(seeded[0].id, channel: channel.id)
        #expect(model.webhookError == nil)
        #expect(model.webhooksByChannel[channel.id]?.count == seeded.count - 1)
    }

    @Test func unimplementedServiceThrowsInsteadOfSucceeding() async {
        let service = BareService()
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.channelWebhooks(channel: 1)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.createChannelWebhook(channel: 1, name: "x", avatar: nil)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            try await service.deleteWebhook(2)
        }
    }

    @Test func tokenIsMaskedUntilRevealed() {
        let webhook = Webhook(id: 1, name: "Build bot", channelID: 2, token: "abcdefgh1234")
        let masked = webhook.maskedToken
        #expect(masked?.hasSuffix("1234") == true)
        #expect(masked?.contains("abcdefgh") == false)
        #expect(masked?.count == 12)
        #expect(Webhook(id: 1, name: "Build bot", channelID: 2).maskedToken == nil)
        #expect(Webhook(id: 1, name: "Build bot", channelID: 2, token: "").maskedToken == nil)
    }

    /// The token could be seen, but neither selected nor copied.
    @Test func theURLAndTheTokenCanBeCopied() throws {
        let webhook = Webhook(id: 1, name: "Build bot", channelID: 2, token: "abc-DEF_1234")
        #expect(webhook.url?.absoluteString == "https://discord.com/api/webhooks/1/abc-DEF_1234")
        // A channel follower has no token, so there is nothing to post with.
        #expect(Webhook(id: 1, name: "News", channelID: 2).url == nil)
        #expect(Webhook(id: 1, name: "News", channelID: 2, token: "").url == nil)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        WebhookCopyButton(label: "Copy", value: try #require(webhook.url).absoluteString, pasteboard: pasteboard).copy()
        #expect(pasteboard.string(forType: .string) == "https://discord.com/api/webhooks/1/abc-DEF_1234")
    }

    /// A shown token used to be cut in the middle, however long it was looked at.
    @Test func aRevealedAddressIsShownWhole() throws {
        let webhook = Webhook(id: 1_234_567_890_123_456_789, name: "Build bot", channelID: 2, token: String(repeating: "aB3-_xYz", count: 8) + "1234")
        func height(revealed: Bool, width: CGFloat) -> CGFloat {
            NSHostingView(rootView: WebhookTokenRow(webhook: webhook, isRevealed: revealed).frame(width: width)).fittingSize.height
        }
        #expect(height(revealed: false, width: 260) < 20)
        let font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
        let length = try #require(webhook.url).absoluteString.size(withAttributes: [.font: font]).width
        // As many lines as the address needs beside the two buttons.
        #expect(height(revealed: true, width: 260) >= (length / 215).rounded(.up) * 12)
        #expect(height(revealed: true, width: length + 60) < 20)
    }
}
