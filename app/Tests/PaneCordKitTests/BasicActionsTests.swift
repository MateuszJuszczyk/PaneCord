import Foundation
import Testing
@testable import PaneCordKit

@Test func mockTypingAndPinsAreChannelScoped() async throws {
    let client = MockDiscordClient(now: Date(timeIntervalSince1970: 1_700_000_000), messagesPerChannel: 10)
    let channels = try await client.privateChannels()
    let channel = try #require(channels.first?.id)
    try await client.sendTyping(channel: channel)
    let history = try await client.messages(channel: channel, before: nil, limit: 10)
    let target = try #require(history.first)
    try await client.setPin(channel: channel, message: target.id, pinned: true)
    let pins = try await client.pins(channel: channel)
    #expect(pins.map(\.id) == [target.id])
    try await client.setPin(channel: channel, message: target.id, pinned: false)
    let fallback = try await client.pins(channel: channel)
    #expect(fallback.count == 3)
}

@Test func mockForwardCreatesForwardedMessageInTheTargetChannel() async throws {
    let client = MockDiscordClient(now: Date(timeIntervalSince1970: 1_700_000_000), messagesPerChannel: 6)
    let channels = try await client.privateChannels()
    let source = try #require(channels.first?.id)
    let target = try #require(channels.dropFirst().first?.id)
    let page = try await client.messages(channel: source, before: nil, limit: 1)
    let message = try #require(page.first)
    let forwarded = try await client.forwardMessage(message, to: target)
    #expect(forwarded.channelID == target)
    #expect(forwarded.forward?.content == message.content)
    let history = try await client.messages(channel: target, before: nil, limit: 10)
    #expect(history.contains { $0.id == forwarded.id })
}

@Test func mockGroupDMLifecycleIsExplicit() async throws {
    let client = MockDiscordClient(now: Date(timeIntervalSince1970: 1_700_000_000), messagesPerChannel: 2)
    let relationships = try await client.relationships()
    let friends = relationships.compactMap(\.user)
    let recipients = Array(friends.prefix(2).map(\.id))
    let group = try await client.createGroupDM(recipients: recipients)
    #expect(group.isGroup)
    let renamed = try await client.editGroupDM(channel: group.id, name: "Crew", clearName: false, icon: nil, clearIcon: false)
    #expect(renamed.name == "Crew")
    let extra = try #require(friends.first { !recipients.contains($0.id) }?.id)
    try await client.addGroupRecipient(channel: group.id, user: extra)
    let afterAdd = try await client.privateChannels()
    #expect(afterAdd.first { $0.id == group.id }?.recipients.contains { $0.id == extra } == true)
    try await client.removeGroupRecipient(channel: group.id, user: extra)
    try await client.leaveChannel(group.id)
    let afterLeave = try await client.privateChannels()
    #expect(afterLeave.contains { $0.id == group.id } == false)
}

@Test func mockInviteAndMemberSearchAreDeterministic() async throws {    let client = MockDiscordClient(now: Date(timeIntervalSince1970: 1_700_000_000), messagesPerChannel: 2)
    let preview = try await client.invitePreview(code: "panecord")
    #expect(preview.guildID != nil)
    #expect(preview.guildName?.isEmpty == false)
    let joined = try await client.joinInvite(code: "panecord")
    #expect(joined.id == preview.guildID)
    let nodes = try await client.guilds()
    let guild = try #require(nodes.flatMap(\.allGuilds).first?.id)
    let members = try await client.searchGuildMembers(guild: guild, query: "a", limit: 10)
    #expect(members.count <= 10)
    let me = try await client.currentUser()
    let profile = try await client.userProfile(user: me.id, guild: guild)
    #expect(profile.user.id == me.id)
}

@Test @MainActor func pinnedStateUpdatesLoadedRowsWithoutInventingMissingOnes() async throws {
    let client = MockDiscordClient(now: Date(timeIntervalSince1970: 1_700_000_000), messagesPerChannel: 5)
    let channel = try #require(try await client.privateChannels().first?.id)
    let timeline = ChannelTimeline(channelID: channel, service: client)
    await timeline.loadInitial()
    let first = try #require(timeline.messages.first)
    timeline.setPinned(id: first.id, pinned: true)
    #expect(timeline.messages.first { $0.id == first.id }?.pinned == true)
    timeline.setPinned(id: 999_999, pinned: true)
    #expect(timeline.messages.contains { $0.id == 999_999 } == false)
}

@Test func mockPresenceAndCustomStatusUpdateTheCurrentUser() async throws {
    let client = MockDiscordClient(now: Date(timeIntervalSince1970: 1_700_000_000), messagesPerChannel: 2)
    try await client.setPresence(status: .dnd, customStatus: "busy")
    let busy = try await client.currentUser()
    #expect(busy.status == .dnd)
    #expect(busy.activities == ["busy"])
    try await client.setPresence(status: .online, customStatus: nil)
    let online = try await client.currentUser()
    #expect(online.status == .online)
    #expect(online.activities.isEmpty)
}

@Test @MainActor func draftsAreBoundedAndChannelScoped() {
    let model = AppModel(service: MockDiscordClient(), persistsAppearance: false, persistsDrafts: false)
    model.setDraft("hello", for: 1)
    model.setDraft("world", for: 2)
    #expect(model.draft(for: 1) == "hello")
    #expect(model.draft(for: 2) == "world")
    model.setDraft("", for: 1)
    #expect(model.draft(for: 1).isEmpty)
    model.setDraft(String(repeating: "x", count: 5_000), for: 3)
    #expect(model.draft(for: 3).count == 4_000)
}

@Test func notificationPolicyRequiresMentionOrDMAndSuppressesForeground() {
    let dm = IncomingNotification(channel: 1, message: 10, guild: nil, authorID: 2,
                                  authorName: "two", content: "hi", mentionsMe: false, isDM: true)
    #expect(NotificationService.shouldDeliver(dm, selectedChannel: nil, enabled: true, appActive: false))
    #expect(!NotificationService.shouldDeliver(dm, selectedChannel: 1, enabled: true, appActive: true))
    #expect(NotificationService.shouldDeliver(dm, selectedChannel: 2, enabled: true, appActive: true))
    let guild = IncomingNotification(channel: 3, message: 11, guild: 4, authorID: 2,
                                     authorName: "two", content: "hi", mentionsMe: false, isDM: false)
    #expect(!NotificationService.shouldDeliver(guild, selectedChannel: nil, enabled: true, appActive: false))
    let mention = IncomingNotification(channel: 3, message: 11, guild: 4, authorID: 2,
                                       authorName: "two", content: "hi", mentionsMe: true, isDM: false)
    #expect(NotificationService.shouldDeliver(mention, selectedChannel: nil, enabled: true, appActive: false))
    #expect(!NotificationService.shouldDeliver(mention, selectedChannel: nil, enabled: false, appActive: false))
}
