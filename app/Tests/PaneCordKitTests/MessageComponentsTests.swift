import Foundation
import Testing
@testable import PaneCordKit

private let botMessage = Message(
    id: 500, channelID: 10,
    author: User(id: 900, username: "bot", displayName: "Bot", avatarHue: 0, isBot: true),
    content: "Pick one", timestamp: Date(timeIntervalSince1970: 1_700_000_000), guildID: 3)

private func components(_ raw: String) -> MessageComponents {
    MessageComponents.parse(raw)
}

@Suite struct MessageComponentsParseTests {
    @Test func everyButtonStyleParses() {
        for style in MessageButton.Style.allCases {
            let raw = style == .link
                ? #"[{"type":1,"components":[{"type":2,"style":5,"label":"Docs","url":"https://example.com/docs"}]}]"#
                : #"[{"type":1,"components":[{"type":2,"style":\#(style.rawValue),"label":"Go","custom_id":"go"}]}]"#
            let row = components(raw).rows.first
            #expect(row?.buttons.first?.style == style, "\(style)")
        }
    }

    @Test func webhookControlsUseTheAppNamedByTheMessage() {
        var message = botMessage
        message.interactionApplicationID = 72
        #expect(ComponentInteraction(message: message, customID: "next")?.applicationID == 72)
        message.interactionApplicationID = nil
        #expect(ComponentInteraction(message: message, customID: "next") == nil)
    }

    @Test func aButtonCarriesItsLabelEmojiAndDisabledState() {
        let raw = #"[{"type":1,"components":[{"type":2,"style":3,"label":"Vote","custom_id":"vote","disabled":true,"emoji":{"name":"✅"}}]}]"#
        let button = components(raw).rows.first?.buttons.first
        #expect(button?.label == "Vote")
        #expect(button?.emoji?.character == "✅")
        #expect(button?.disabled == true)
        #expect(button?.customID == "vote")
        #expect(button?.url == nil)
    }

    @Test func aCustomEmojiResolvesToItsCDNURL() {
        let raw = #"[{"type":1,"components":[{"type":2,"style":2,"label":"","custom_id":"x","emoji":{"id":"42","name":"party","animated":true}}]}]"#
        let button = components(raw).rows.first?.buttons.first
        #expect(button?.emoji?.character == nil)
        #expect(button?.emoji?.custom?.url?.absoluteString == "https://cdn.discordapp.com/emojis/42.gif?size=96")
        #expect(button?.title == "party", "an emoji-only button is titled by its emoji")
    }

    @Test func everySelectKindParses() {
        for kind in MessageSelect.Kind.allCases {
            let raw = #"[{"type":1,"components":[{"type":\#(kind.rawValue),"custom_id":"pick","placeholder":"Choose"}]}]"#
            let select = components(raw).rows.first?.select
            #expect(select?.kind == kind, "\(kind)")
            #expect(select?.customID == "pick")
            #expect(select?.placeholder == "Choose")
        }
    }

    @Test func aStringSelectCarriesItsOptionsAndBounds() {
        let raw = #"""
        [{"type":1,"components":[{"type":3,"custom_id":"pick","placeholder":"Choose","min_values":1,"max_values":2,
          "options":[{"label":"One","value":"1","description":"The first"},
                     {"label":"Two","value":"2","emoji":{"name":"🎉"}}]}]}]
        """#
        let select = components(raw).rows.first?.select
        #expect(select?.options.count == 2)
        #expect(select?.options.first?.label == "One")
        #expect(select?.options.first?.description == "The first")
        #expect(select?.options.last?.emoji?.character == "🎉")
        #expect(select?.options.last?.value == "2")
        #expect(select?.minValues == 1)
        #expect(select?.maxValues == 2)
    }

    @Test func theBoundsDefaultToOneAndNeverInvert() {
        let plain = components(#"[{"type":1,"components":[{"type":3,"custom_id":"pick"}]}]"#).rows.first?.select
        #expect(plain?.minValues == 1)
        #expect(plain?.maxValues == 1)

        let inverted = components(#"[{"type":1,"components":[{"type":3,"custom_id":"pick","min_values":4,"max_values":2}]}]"#)
            .rows.first?.select
        #expect(inverted?.minValues == 2, "a minimum above the maximum is clamped to it")
        #expect(inverted?.maxValues == 2)
    }

    @Test func aMalformedComponentYieldsNothingWithoutFailingItsSiblings() {
        let raw = #"""
        [{"type":1,"components":[
            {"type":2,"style":99,"label":"Unknown style","custom_id":"a"},
            {"type":2,"style":1,"label":"Kept","custom_id":"b"},
            {"type":2,"style":1,"label":"No id"},
            {"type":3,"custom_id":""},
            {"type":2,"style":1,"label":"","custom_id":"c"}
        ]}]
        """#
        let row = components(raw).rows.first
        #expect(row?.controls.count == 1)
        #expect(row?.buttons.first?.label == "Kept")
    }

    @Test func aRowWithNoReadableControlIsDropped() {
        let raw = #"[{"type":1,"components":[{"type":2,"style":1,"label":"No id"}]},{"type":1,"components":[{"type":2,"style":2,"label":"Fine","custom_id":"ok"}]}]"#
        let parsed = components(raw)
        #expect(parsed.rows.count == 1)
        #expect(parsed.rows.first?.buttons.first?.label == "Fine")
        #expect(parsed.rows.first?.id == 0, "row ids are renumbered after a drop")
    }

    @Test func aLinkButtonCarryingACustomIDIsRejected() {
        let raw = #"[{"type":1,"components":[{"type":2,"style":5,"label":"Docs","url":"https://example.com","custom_id":"docs"}]}]"#
        #expect(components(raw).isEmpty)
    }

    @Test func aNonLinkButtonCarryingAURLIsRejected() {
        let raw = #"[{"type":1,"components":[{"type":2,"style":1,"label":"Go","custom_id":"go","url":"https://example.com"}]}]"#
        #expect(components(raw).isEmpty)
    }

    @Test func aLinkButtonWithoutAURLIsRejected() {
        let raw = #"[{"type":1,"components":[{"type":2,"style":5,"label":"Docs"}]}]"#
        #expect(components(raw).isEmpty)
    }

    @Test func aPayloadThatIsNotAnArrayOfRowsCarriesNothing() {
        #expect(components("").isEmpty)
        #expect(components("not json").isEmpty)
        #expect(components("{}").isEmpty)
        #expect(components(#"[{"type":17,"components":[]}]"#).isEmpty, "a container is not an action row")
        #expect(components(#"[{"type":1}]"#).isEmpty, "an action row without components carries nothing")
    }

    @Test func aComponentsV2ContainerIsNotAnActionRow() {
        let raw = #"[{"type":17,"components":[{"type":1,"components":[{"type":2,"style":1,"label":"Go","custom_id":"go"}]}]}]"#
        #expect(components(raw).isEmpty, "the parser reads the top-level rows only")
    }
}

@Suite struct MessageControlInteractionTests {
    @Test func aPressOnAnEnabledButtonPostsItsCustomID() {
        let button = MessageButton(style: .primary, label: "Go", customID: "go")
        let interaction = MessageControl.button(button).interaction(message: botMessage)
        #expect(interaction == ComponentInteraction(applicationID: 900, channel: 10, guild: 3,
                                                    message: 500, customID: "go", values: []))
    }

    @Test func aDisabledControlSendsNothing() {
        let button = MessageButton(style: .primary, label: "Go", disabled: true, customID: "go")
        #expect(MessageControl.button(button).interaction(message: botMessage) == nil)

        let select = MessageSelect(kind: .string, customID: "pick",
                                   options: [MessageSelectOption(label: "One", value: "1")], disabled: true)
        #expect(MessageControl.select(select).interaction(message: botMessage, values: ["1"]) == nil)
    }

    @Test func aLinkButtonSendsNothing() {
        let button = MessageButton(style: .link, label: "Docs", url: URL(string: "https://example.com"))
        #expect(MessageControl.button(button).interaction(message: botMessage) == nil)
    }

    @Test func aSelectSendsItsChosenValue() {
        let select = MessageSelect(kind: .string, customID: "pick",
                                   options: [MessageSelectOption(label: "One", value: "1")])
        let interaction = MessageControl.select(select).interaction(message: botMessage, values: ["1"])
        #expect(interaction?.values == ["1"])
        #expect(interaction?.customID == "pick")
    }

    @Test func aPressCarriesTheComponentTypeTheSubmitRouteNeeds() {
        let button = MessageButton(style: .primary, label: "Go", customID: "go")
        #expect(MessageControl.button(button).interaction(message: botMessage)?.componentType == 2)
        for kind in MessageSelect.Kind.allCases {
            let select = MessageSelect(kind: kind, customID: "pick",
                                       options: [MessageSelectOption(label: "One", value: "1")])
            #expect(MessageControl.select(select).interaction(message: botMessage, values: ["1"])?.componentType
                    == kind.rawValue)
        }
    }

    @Test func aSelectOutsideItsBoundsSendsNothing() {
        let select = MessageSelect(kind: .string, customID: "pick",
                                   options: [MessageSelectOption(label: "One", value: "1")],
                                   minValues: 2, maxValues: 2)
        #expect(MessageControl.select(select).interaction(message: botMessage, values: ["1"]) == nil)
        #expect(MessageControl.select(select).interaction(message: botMessage, values: ["1", "2"]) != nil)
    }

    @Test func aMessageWithoutAnAuthorOrChannelCarriesNoInteraction() {
        let anonymous = Message(id: 500, channelID: 10,
                                author: User(id: 0, username: "", displayName: "", avatarHue: 0),
                                content: "", timestamp: Date(timeIntervalSince1970: 0))
        #expect(ComponentInteraction(message: anonymous, customID: "go") == nil)
        #expect(ComponentInteraction(message: botMessage, customID: "") == nil)
    }
}

@MainActor @Suite struct MessageComponentsAnnouncementTests {
    @Test func aButtonRowIsSpokenAsItsLabels() {
        let raw = #"[{"type":1,"components":[{"type":2,"style":1,"label":"Yes","custom_id":"y"},{"type":2,"style":2,"label":"No","custom_id":"n"}]}]"#
        let spoken = MessageAnnouncement.componentText(components(raw))
        #expect(spoken == LocalizedString.string("chat.announcement.components.buttons", "Yes, No"))
    }

    @Test func aSelectRowIsSpokenAsItsPlaceholder() {
        let raw = #"[{"type":1,"components":[{"type":3,"custom_id":"pick","placeholder":"Choose a role"}]}]"#
        let spoken = MessageAnnouncement.componentText(components(raw))
        #expect(spoken == LocalizedString.string("chat.announcement.components.select", "Choose a role"))
    }

    @Test func aSelectWithoutAPlaceholderFallsBackToTheCatalog() {
        let raw = #"[{"type":1,"components":[{"type":3,"custom_id":"pick"}]}]"#
        let select = components(raw).rows.first?.select
        #expect(select?.title == LocalizedString.string("chat.components.selectPlaceholder"))
    }

    @Test func theRowAnnouncementGainsTheComponentSegment() {
        let raw = #"[{"type":1,"components":[{"type":2,"style":1,"label":"Yes","custom_id":"y"}]}]"#
        let plain = MessageAnnouncement.text(for: botMessage)
        let withComponents = MessageAnnouncement.text(for: botMessage, components: components(raw))
        #expect(withComponents.hasPrefix(plain))
        #expect(withComponents.hasSuffix(LocalizedString.string("chat.announcement.components.buttons", "Yes")))
    }

    @Test func aMessageWithoutComponentsKeepsItsAnnouncement() {
        #expect(MessageAnnouncement.text(for: botMessage, components: .none) == MessageAnnouncement.text(for: botMessage))
    }
}

/// Records every component interaction it is asked to post, and answers with one fixed body.
private actor RecordingComponentService: DiscordClientService {
    private(set) var interactions: [ComponentInteraction] = []
    private let body: String
    private let failure: Error?

    init(body: String = #"{"type":4,"data":{"content":"done","flags":64}}"#, failure: Error? = nil) {
        self.body = body
        self.failure = failure
    }

    func currentUser() async throws -> User { User(id: 1, username: "me", displayName: "Me", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        throw DiscordServiceError.sendFailed("no transport")
    }
    func sendComponentInteraction(_ interaction: ComponentInteraction) async throws -> String {
        interactions.append(interaction)
        if let failure { throw failure }
        return body
    }
}

@MainActor @Suite struct ComponentInteractionModelTests {
    private func interaction(_ customID: String = "go", values: [String] = []) -> ComponentInteraction {
        ComponentInteraction(applicationID: 900, channel: 10, guild: 3, message: 500,
                             customID: customID, values: values)
    }

    @Test func aPressSendsExactlyOneInteractionAndFoldsTheAnswerIntoTheNotice() async {
        let service = RecordingComponentService()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.sendComponentInteraction(interaction())
        let sent = await service.interactions
        #expect(sent == [interaction()])
        #expect(model.interactionNotice == InteractionNotice(channel: 10, text: "done", ephemeral: true))
        #expect(model.commandError == nil)
    }

    @Test func aSecondPressIsASecondInteraction() async {
        let service = RecordingComponentService()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.sendComponentInteraction(interaction())
        await model.sendComponentInteraction(interaction("other"))
        let sent = await service.interactions
        #expect(sent.count == 2)
    }

    @Test func aPublicAnswerLeavesNoNotice() async {
        let service = RecordingComponentService(body: #"{"type":4,"data":{"content":"done"}}"#)
        let model = AppModel(service: service, persistsAppearance: false)
        await model.sendComponentInteraction(interaction())
        #expect(model.interactionNotice == nil, "the gateway delivers a public answer itself")
    }

    @Test func aFailureSurfacesThroughTheErrorProperty() async {
        let service = RecordingComponentService(failure: DiscordServiceError.sendFailed("no transport"))
        let model = AppModel(service: service, persistsAppearance: false)
        await model.sendComponentInteraction(interaction())
        #expect(model.commandError != nil)
        #expect(model.interactionNotice == nil)
    }

    @Test func aChannelOfZeroFailsWithoutCallingTheService() async {
        let service = RecordingComponentService()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.sendComponentInteraction(ComponentInteraction(applicationID: 900, channel: 0, message: 500,
                                                                  customID: "go"))
        let sent = await service.interactions
        #expect(sent.isEmpty)
        #expect(model.commandError != nil)
    }

    @Test func theMockClientRecordsTheInteractionItAccepted() async {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.sendComponentInteraction(interaction("pick", values: ["1"]))
        let recorded = await mock.lastComponentInteraction
        #expect(recorded?.customID == "pick")
        #expect(recorded?.values == ["1"])
        #expect(model.interactionNotice?.text == "ok")
    }

    @Test func theMockClientFailsWhenToldTo() async {
        let mock = MockDiscordClient()
        await mock.setFailComponentInteractions(true)
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.sendComponentInteraction(interaction())
        let recorded = await mock.lastComponentInteraction
        #expect(model.commandError != nil)
        #expect(recorded == nil)
    }
}

@Suite struct MessageComponentsFromTreeTests {
    private func node(_ kind: Int, parent: Int? = nil, style: Int = 0, label: String? = nil,
                      customID: String? = nil, url: URL? = nil, disabled: Bool = false,
                      placeholder: String? = nil, minValues: Int? = nil, maxValues: Int? = nil,
                      options: [MessageSelectOption] = [], emoji: ComponentEmoji? = nil,
                      accessory: Bool = false) -> MessageComponent {
        MessageComponent(parent: parent, kind: kind, isAccessory: accessory, label: label, url: url,
                         style: style, customID: customID, placeholder: placeholder,
                         minValues: minValues, maxValues: maxValues, options: options,
                         emoji: emoji, disabled: disabled)
    }

    @Test func aRowAndItsButtonsBecomeOneActionRow() {
        let tree = [
            node(1),
            node(2, parent: 0, style: 1, label: "Yes", customID: "vote:yes"),
            node(2, parent: 0, style: 5, label: "Docs", url: URL(string: "https://example.com")),
            node(2, parent: 0, style: 2, label: "Off", customID: "off", disabled: true),
        ]
        let rows = MessageComponents.from(tree).rows
        #expect(rows.count == 1)
        #expect(rows[0].buttons.count == 3)
        #expect(rows[0].buttons[0].customID == "vote:yes")
        #expect(rows[0].buttons[1].url == URL(string: "https://example.com"))
        #expect(rows[0].buttons[1].customID == nil)
        #expect(rows[0].buttons[2].disabled)
    }

    @Test func aSelectKeepsItsOptionsAndBounds() {
        let tree = [
            node(1),
            node(3, parent: 0, customID: "pick", placeholder: "Choose", minValues: 1, maxValues: 2,
                 options: [MessageSelectOption(label: "One", description: "first", value: "1"),
                           MessageSelectOption(label: "Two", value: "2")]),
        ]
        let select = MessageComponents.from(tree).rows.first?.select
        #expect(select?.kind == .string)
        #expect(select?.customID == "pick")
        #expect(select?.placeholder == "Choose")
        #expect(select?.minValues == 1)
        #expect(select?.maxValues == 2)
        #expect(select?.options.map(\.value) == ["1", "2"])
        #expect(select?.options.first?.description == "first")
    }

    @Test func sectionAccessoriesAndNestedSelectsUseTheProjectedControl() throws {
        let accessory = node(2, parent: 4, style: 1, label: "Details", customID: "details", accessory: true)
        #expect(MessageComponents.control(accessory)?.customID == "details")
        let select = node(3, parent: 5, customID: "choice", options: [MessageSelectOption(label: "One", value: "1")])
        guard case .select(let value) = MessageComponents.control(select) else {
            Issue.record("Expected a nested select")
            return
        }
        #expect(value.options.map(\.value) == ["1"])
        let mixed = node(2, parent: 4, style: 1, label: "Malformed", customID: "other",
                         url: URL(string: "https://example.com"), accessory: true)
        #expect(MessageComponents.control(mixed) == nil)
    }

    @Test func aNodeOutsideARowIsIgnored() {
        let tree = [
            node(2, style: 1, label: "Orphan", customID: "orphan"),
            node(1),
            node(2, parent: 1, style: 1, label: "Kept", customID: "kept"),
        ]
        let rows = MessageComponents.from(tree).rows
        #expect(rows.count == 1)
        #expect(rows[0].buttons.map(\.customID) == ["kept"])
    }

    @Test func anAccessoryButtonIsNotAnActionRowControl() {
        let tree = [
            node(1),
            node(2, parent: 0, style: 1, label: "Accessory", customID: "a", accessory: true),
        ]
        #expect(MessageComponents.from(tree).isEmpty)
    }

    @Test func aControlWithoutAnIDOrALabelIsDropped() {
        let tree = [
            node(1),
            node(2, parent: 0, style: 1, label: "No id"),
            node(2, parent: 0, style: 1, customID: "noLabel"),
            node(3, parent: 0, placeholder: "No id"),
            node(2, parent: 0, style: 9, label: "Bad style", customID: "bad"),
        ]
        #expect(MessageComponents.from(tree).isEmpty)
    }

    @Test func anEmojiOnlyButtonStillRenders() {
        let tree = [
            node(1),
            node(2, parent: 0, style: 1, customID: "emoji", emoji: ComponentEmoji(name: "🎉")),
        ]
        let button = MessageComponents.from(tree).rows.first?.buttons.first
        #expect(button?.title == "🎉")
        #expect(button?.customID == "emoji")
    }

    @Test func anEmptyTreeHasNoRows() {
        #expect(MessageComponents.from([]).isEmpty)
    }
}

@MainActor @Suite struct MessageSelectOptionsTests {
    private let select = MessageSelect(kind: .user, customID: "pick")

    private func options() -> MessageSelectOptions {
        MessageSelectOptions(members: [MessageSelectOption(label: "Ada", value: "1")],
                             roles: [MessageSelectOption(label: "Mod", value: "2")],
                             channels: [MessageSelectOption(label: "#general", value: "3")])
    }

    @Test func eachGuildKindResolvesFromItsOwnList() {
        #expect(options().options(for: MessageSelect(kind: .user, customID: "p"))?.map(\.value) == ["1"])
        #expect(options().options(for: MessageSelect(kind: .role, customID: "p"))?.map(\.value) == ["2"])
        #expect(options().options(for: MessageSelect(kind: .channel, customID: "p"))?.map(\.value) == ["3"])
        #expect(options().options(for: MessageSelect(kind: .mentionable, customID: "p"))?.map(\.value)
                == ["1", "2"])
    }

    @Test func aStringSelectKeepsItsOwnOptions() {
        #expect(options().options(for: select.kind == .string ? select : MessageSelect(kind: .string, customID: "p")) == nil)
    }

    @Test func anEmptySourceOffersNothing() {
        #expect(MessageSelectOptions.none.isEmpty)
        #expect(MessageSelectOptions.none.options(for: select) == nil)
    }

    @Test func theModelBuildsTheListsFromTheLoadedGuild() async {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        let guild = model.guildNodes.first?.id
        let built = model.selectOptions(guild: guild)
        #expect(!built.members.isEmpty)
        #expect(!built.channels.isEmpty)
        #expect(built.channels.allSatisfy { $0.label.hasPrefix("#") })
        #expect(model.selectOptions(guild: nil).isEmpty, "a DM has no guild-scoped choices")
        #expect(model.selectOptions(guild: 0).isEmpty)
    }
}
