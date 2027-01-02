import Observation
import SwiftUI

struct MessagePresentationIdentity: Hashable {
    var channelID: Snowflake
    var messageID: Snowflake
}

/// Everything a row needs besides the item itself. Passed by value into NSHostingView rows.
struct RowContext: Equatable {
    var density: Density
    var accent: AccentChoice
    var meID: Snowflake?
    var roleColors: [Snowflake: UInt32]
    var displayNames: [Snowflake: String]
    /// The account's message-display choices, applied to the body.
    var display = MessageDisplayPreferences()
    /// Whether the account enables Copy ID actions in the row and its author profile.
    var developerMode = false
    var scope: SidebarScope?
    /// Imported fonts and theme metrics.
    var type = TypographyStyle()
    /// A custom theme's text colours; nil keeps the system label colours.
    var textColors: ThemeTextColors?
    /// Messages a JS plugin finished transforming since they were drawn. Like the
    /// per-person tables below, this reloads only those rows — it is not part of
    /// `sharesRows` or the layout key.
    var pluginDisplayLandings: Set<Snowflake> = []
    /// Kept, not looked up: heights are saved with their context and compared after a switch.
    var language = LocalizedString.override

    /// Only these fields change row height.
    var layoutKey: RowLayoutKey { RowLayoutKey(density: density, display: display, type: type, language: language) }

    /// What every row draws. The per-person name and colour tables are compared separately
    /// (`peopleChanged`), so a member-list update reloads only the rows of people whose name
    /// or colour changed instead of re-measuring the whole list. `==` stays synthesized so
    /// SwiftUI still sees those table changes.
    func sharesRows(with other: RowContext) -> Bool {
        density == other.density && accent == other.accent && meID == other.meID
            && display == other.display && developerMode == other.developerMode
            && type == other.type && textColors == other.textColors
    }

    /// People whose display name or role colour differs between two contexts.
    func peopleChanged(from old: RowContext) -> Set<Snowflake> {
        let namesSame = displayNames == old.displayNames
        let colorsSame = roleColors == old.roleColors
        if namesSame && colorsSame { return [] }
        var changed: Set<Snowflake> = []
        if !namesSame {
            for (id, value) in displayNames where old.displayNames[id] != value { changed.insert(id) }
            for id in old.displayNames.keys where displayNames[id] == nil { changed.insert(id) }
        }
        if !colorsSame {
            for (id, value) in roleColors where old.roleColors[id] != value { changed.insert(id) }
            for id in old.roleColors.keys where roleColors[id] == nil { changed.insert(id) }
        }
        return changed
    }

    /// Messages whose plugin display transform landed since `old` was built.
    func pluginLandingsChanged(from old: RowContext) -> Set<Snowflake> {
        pluginDisplayLandings.subtracting(old.pluginDisplayLandings)
    }
}

@MainActor @Observable
final class RowActions {
    /// The message the composer edits. Its row is marked, and the others step back.
    @ObservationIgnored var editing: EditComposerState?
    enum KeyboardDestination { case edit, reactions }
    @ObservationIgnored private var keyboardReturn: (KeyboardDestination, () -> Void)?

    func rememberKeyboardReturn(_ destination: KeyboardDestination, restore: @escaping () -> Void) {
        keyboardReturn = (destination, restore)
    }

    func finishKeyboardAction(_ destination: KeyboardDestination) {
        guard let (pending, restore) = keyboardReturn, pending == destination else { return }
        keyboardReturn = nil
        // AppKit still reports the closing sheet as attached from its completion
        // handler. Let it detach and restore its responder before returning to
        // the row. A new menu action or a new sheet supersedes this one.
        DispatchQueue.main.async { [weak self] in
            guard let self, keyboardReturn == nil else { return }
            restore()
        }
    }

    /// The selected text when it touches this message, which "Copy Text" then copies.
    @ObservationIgnored var selectedText: ((Message) -> String?)?
    /// Whether holding Shift talks in a call, which then keeps the key from the action wheel.
    @ObservationIgnored var talksWithShift: () -> Bool = { false }
    var gifFavorites: AccountGIFFavoriteStore?
    let spoilers = SpoilerRevealState()
    var chooseReaction: ((Message) -> Void)?
    var react: ((Message, Reaction) -> Void)?
    /// Adds or removes the account's super reaction. Nil hides the super-reaction entries.
    var reactBurst: ((Message, Reaction) -> Void)?
    /// Opens the reaction picker in super-reaction mode.
    var chooseBurstReaction: ((Message) -> Void)?
    var reactionPending: (Message, Reaction) -> Bool = { _, _ in false }
    /// One page of the users behind a reaction, read from `after`. Nil hides the "Who
    /// reacted" entry on the pill.
    var reactionUsers: (@MainActor (Message, Reaction, Snowflake?) async -> [User])?
    var retry: (String) -> Void = { _ in }
    var canReply: () -> Bool = { true }
    var reply: (Message) -> Void = { _ in }
    /// Shows a message of this channel, also one that is not loaded.
    var openMessage: ((Snowflake) -> Void)?
    /// Goes to the message that one answers. Nil when there is none to show.
    func openReplied(by message: Message) -> (() -> Void)? {
        guard let reply = message.reply, reply.state != .deleted, let openMessage else { return nil }
        return { openMessage(reply.messageID) }
    }
    var edit: (Message) -> Void = { _ in }
    /// Asks first.
    var delete: (Message) -> Void = { _ in }
    var deleteAtOnce: ((Message) -> Void)?
    /// A click with Shift held skips the question, like in Discord.
    func clickedDelete(_ message: Message, shift: Bool = NSEvent.modifierFlags.contains(.shift)) {
        if shift, let deleteAtOnce { deleteAtOnce(message) } else { delete(message) }
    }
    var pollVote: (@MainActor (Message, [UInt64]) async throws -> Void)?
    var pollEnd: (@MainActor (Message) async throws -> Void)?
    var createThread: ((Message) -> Void)?
    var canCreateThread: (Message) -> Bool = { _ in false }
    var pin: ((Message, Bool) -> Void)?
    /// Whether the current user may pin or unpin messages in this channel.
    var canPin: (Message) -> Bool = { _ in false }
    /// Marks the message (and everything after it) unread. Nil hides the entry.
    var markUnread: ((Message) -> Void)?
    var canMarkUnread: (Message) -> Bool = { _ in false }
    var forward: ((Message) -> Void)?
    var canForward: (Message) -> Bool = { _ in true }
    var publish: ((Message) -> Void)?
    /// Whether the current user may publish messages in this announcement channel.
    var canPublish: (Message) -> Bool = { _ in false }
    /// Whether the current user may delete another member's message here.
    var canModerate: (Message) -> Bool = { _ in false }
    /// Reports a message to Discord. Nil hides the entry.
    var report: ((Message) -> Void)?
    var loadProfile: ((Snowflake) async -> UserProfile?)?
    /// The thread a message started, for the card under it. Nil hides thread cards.
    var threadCard: ((Message) -> ThreadCardInfo?)?
    var openThread: ((Snowflake) -> Void)?
    /// Resolves an invite code for its card. Nil hides invite cards.
    var invitePreview: (@MainActor (String) async -> InvitePreview?)?
    /// Joins the server an invite names. True when the account is in afterwards.
    var joinInvite: (@MainActor (String) async -> Bool)?
    var isGuildMember: (Snowflake) -> Bool = { _ in false }
    /// Follows a Discord link (channel, message, invite...) inside the app.
    var openLink: (@MainActor (DeepLink) -> Void)?
    /// The author's current presence. Rows keep the author they were drawn with, so the
    /// profile card reads status and activities here when it opens.
    var liveAuthor: ((Snowflake) -> User?)?
    /// The account's private note about one author, or nil when it has none.
    var note: ((Snowflake) -> String?)?
    /// Saves one author's note. Nil hides the note editor in the profile card.
    var saveNote: ((Snowflake, String) async -> Bool)?
    /// Opens a DM with the user and sends text there (the profile card's message field).
    var messageUser: ((Snowflake, String) async -> Bool)?
    /// The right-click menu of an author's avatar and name. Nil leaves the row's own menu.
    var userMenu: ((User) -> AnyView)?
    /// One author's badge catalog. Nil hides the badge row in the profile card.
    var loadBadges: ((Snowflake) async -> [UserBadge])?
    /// One author's profile effect artwork. Nil hides the effect in the profile card.
    var loadProfileEffect: ((Snowflake) async -> ProfileEffect?)?
    /// Frames, boards and server-profile editing for one author's card.
    var profileExtras: ((Snowflake) -> ProfileCardLoaders)?
    /// The model a server tag popout reads its server from; hosted rows have no environment.
    weak var tagSource: AppModel?
    /// Posts one component interaction. Nil leaves the controls visible but inert.
    var componentInteraction: (@MainActor (ComponentInteraction) async -> Void)?
}

/// Spoken form of one message row: author and time, then the body, then reply, edit, reaction
/// and attachment state. The row hides its own text fragments so VoiceOver reads this once.
@MainActor
enum MessageAnnouncement {
    static func text(for message: Message, names: [Snowflake: String] = [:], calendar: Calendar = .current,
                     components: MessageComponents = .none, showsEmbeds: Bool = true) -> String {
        var segments = ["\(names[message.author.id] ?? message.author.displayName), \(timestamp(message.timestamp, calendar: calendar))"]
        let spokenBody = bodyText(message, showsEmbeds: showsEmbeds)
        if !spokenBody.isEmpty { segments.append(spokenBody) }
        if let reply = message.reply { segments.append(replyText(reply, names: names)) }
        if message.editedAt != nil { segments.append(LocalizedString.string("chat.row.edited")) }
        let spokenReactions = reactionText(message.reactions)
        if !spokenReactions.isEmpty { segments.append(spokenReactions) }
        let spokenAttachments = attachmentText(message.attachments)
        if !spokenAttachments.isEmpty { segments.append(spokenAttachments) }
        let spokenComponents = componentText(components)
        if !spokenComponents.isEmpty { segments.append(spokenComponents) }
        return segments.joined(separator: ". ")
    }

    /// The controls a message carries, row by row: a select's placeholder, or the button
    /// labels. Each control keeps its own label, so this only names the row.
    static func componentText(_ components: MessageComponents) -> String {
        components.rows.compactMap { row -> String? in
            if let select = row.select {
                return LocalizedString.string("chat.announcement.components.select", select.title)
            }
            let labels = row.buttons.map(\.title).filter { !$0.isEmpty }
            guard !labels.isEmpty else { return nil }
            return LocalizedString.string("chat.announcement.components.buttons", labels.joined(separator: ", "))
        }.joined(separator: ". ")
    }

    private struct TimestampCacheKey: Hashable {
        var minuteBucket: Int64
        var dayEpoch: Int64
        var tzOffset: Int
        var localeID: String
    }
    private static var timestampCache: [TimestampCacheKey: String] = [:]
    private static var cachedDayAnchor: (checkedAt: TimeInterval, tzOffset: Int, todayStart: TimeInterval, yesterdayStart: TimeInterval)?

    /// The header's timestamp in the same words it shows.
    static func timestamp(_ date: Date, calendar: Calendar = .current) -> String {
        let isSystemCurrent = calendar == Calendar.current
        if isSystemCurrent {
            let now = Date().timeIntervalSinceReferenceDate
            let tzOffset = calendar.timeZone.secondsFromGMT()
            let anchor: (todayStart: TimeInterval, yesterdayStart: TimeInterval)
            if let cached = cachedDayAnchor, cached.tzOffset == tzOffset, now - cached.checkedAt < 1.0,
               now >= cached.todayStart, now < cached.todayStart + 86_400 {
                anchor = (cached.todayStart, cached.yesterdayStart)
            } else {
                let today = calendar.startOfDay(for: Date(timeIntervalSinceReferenceDate: now))
                let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today.addingTimeInterval(-86_400)
                let tStart = today.timeIntervalSinceReferenceDate
                let yStart = yesterday.timeIntervalSinceReferenceDate
                cachedDayAnchor = (now, tzOffset, tStart, yStart)
                anchor = (tStart, yStart)
            }
            let minute = Int64(floor(date.timeIntervalSince1970 / 60.0))
            let key = TimestampCacheKey(minuteBucket: minute, dayEpoch: Int64(anchor.todayStart), tzOffset: tzOffset, localeID: LocalizedString.locale.identifier)
            if let hit = timestampCache[key] { return hit }
            let t = date.timeIntervalSinceReferenceDate
            let formatted: String
            if t >= anchor.todayStart && t < anchor.todayStart + 86_400 {
                formatted = LocalizedString.string("chat.row.todayAt", date.localized(date: .omitted, time: .shortened))
            } else if t >= anchor.yesterdayStart && t < anchor.todayStart {
                formatted = LocalizedString.string("chat.row.yesterdayAt", date.localized(date: .omitted, time: .shortened))
            } else {
                formatted = date.localized(date: .numeric, time: .shortened)
            }
            if timestampCache.count > 4_000 { timestampCache.removeAll(keepingCapacity: true) }
            timestampCache[key] = formatted
            return formatted
        }
        let time = date.localized(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) { return LocalizedString.string("chat.row.todayAt", time) }
        if calendar.isDateInYesterday(date) { return LocalizedString.string("chat.row.yesterdayAt", time) }
        return date.localized(date: .numeric, time: .shortened)
    }

    /// Markdown, mentions and custom emoji resolved to the text a reader would say aloud.
    static func bodyText(_ message: Message, showsEmbeds: Bool = true) -> String {
        guard !(message.hideContent && showsEmbeds), !message.content.isEmpty else { return "" }
        if message.customEmoji.isEmpty && !message.content.contains("||") && MessageContentRenderer.isPlainInlineText(message.content) {
            return message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let mentions = MessageContentRenderer.mentionTable(message)
        let key = BodyKey(content: message.content, emoji: message.customEmoji, mentions: mentions)
        if let hit = bodyCache[key] { return hit }
        let rich = MessageContentRenderer.rich(message.content, mentions, message.customEmoji, .monochrome,
                                               concealUnclosed: true).presentation(revealed: [])
        var text = ""
        for (index, part) in rich.parts.enumerated() {
            text += String(part.characters)
            if index < rich.emoji.count { text += rich.emoji[index].name }
        }
        let spoken = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if bodyCache.count > 4_000 { bodyCache.removeAll(keepingCapacity: true) }
        bodyCache[key] = spoken
        return spoken
    }

    private struct BodyKey: Hashable {
        var content: String
        var emoji: [CustomEmoji]
        var mentions: [MentionRef]
    }
    /// Rows ask for this on every body pass, so the parse is kept out of the scroll path.
    private static var bodyCache: [BodyKey: String] = [:]

    /// Drops the spoken timestamp and body caches, for logout and memory pressure.
    static func clearCaches() {
        timestampCache.removeAll()
        cachedDayAnchor = nil
        bodyCache.removeAll()
    }

    static func replyText(_ reply: ReplyPreview, names: [Snowflake: String] = [:]) -> String {
        let author = names[reply.author.id] ?? reply.author.displayName
        switch reply.state {
        case .present:
            guard !(reply.excerpt.isEmpty && reply.hasMedia) else { return LocalizedString.string("chat.announcement.replyAttachment", author) }
            let excerpt = SpoilerParser.preview(reply.excerpt, mayBeTruncated: true).replacingOccurrences(of: "\n", with: " ")
            return LocalizedString.string("chat.announcement.replyExcerpt", author, excerpt)
        case .deleted: return LocalizedString.string("chat.announcement.replyDeleted", author)
        case .unknown: return LocalizedString.string("chat.announcement.replyUnavailable", author)
        }
    }

    static func reactionText(_ reactions: [Reaction]) -> String {
        guard !reactions.isEmpty else { return "" }
        let counts = reactions.map { "\($0.custom?.name ?? $0.emoji) \($0.count)" }.joined(separator: ", ")
        return reactions.count == 1
            ? LocalizedString.string("chat.announcement.reactions.one", counts)
            : LocalizedString.string("chat.announcement.reactions.other", reactions.count, counts)
    }

    static func attachmentText(_ attachments: [Attachment]) -> String {
        attachments.map { attachment in
            let name = attachment.isSpoiler ? LocalizedString.string("composer.format.spoiler") : attachment.filename
            return LocalizedString.string("chat.announcement.attachment", kindWord(attachment.kind), name)
        }.joined(separator: ". ")
    }

    private static func kindWord(_ kind: Attachment.Kind) -> String {
        switch kind {
        case .image: LocalizedString.string("chat.announcement.kind.image")
        case .video: LocalizedString.string("chat.announcement.kind.video")
        case .audio: LocalizedString.string("chat.announcement.kind.audio")
        case .voice: LocalizedString.string("chat.announcement.kind.voice")
        case .file: LocalizedString.string("chat.announcement.kind.file")
        }
    }
}

struct MessageRowView: View {
    var item: TimelineItem
    var context: RowContext
    var actions: RowActions?
    /// The action rows the message carries. `Message` does not carry the raw component
    /// payload yet, so the caller parses it and passes the result in.
    var components: MessageComponents = .none
    /// The guild-scoped choices a select menu resolves from.
    var selectOptions: MessageSelectOptions = .none
    /// True when mounted inside the offscreen height sizer: skips interactive modifiers,
    /// hover/context menus, profile popovers, and VoiceOver text synthesis without changing layout.
    var isMeasuring: Bool = false

    private var gifFavorites: GIFFavorites? {
        guard !isMeasuring, let account = context.meID, let store = actions?.gifFavorites, store.account == account else { return nil }
        return GIFFavorites(account: account, store: store)
    }

    var body: some View {
        Group {
            switch item {
            case .start(let start): ChannelStartRow(start: start)
            case .day(let date): DaySeparator(date: date)
            case .message(let stored, let groupStart):
                // Plugin hook: enabled plugins may rewrite the message for drawing.
                let message = PluginHost.shared.displayMessage(stored)
                if message.systemText != nil {
                    SystemMessageRow(message: message, context: context, actions: actions)
                } else {
                    // A caller that parses the payload itself wins; otherwise the rows come
                    // from the component tree the core already projected.
                    let rows = components.isEmpty ? MessageComponents.from(message.components) : components
                    let row = MessageRow(message: message, groupStart: groupStart, context: context, actions: actions,
                                         components: rows, selectOptions: selectOptions, isMeasuring: isMeasuring)
                        .environment(\.animatesInlineEmoji, context.display.animatesEmoji && !isMeasuring)
                        .environment(\.spoilerContext, SpoilerContext(state: actions?.spoilers ?? SpoilerRevealState.fallback,
                            message: .init(channelID: message.channelID, messageID: message.id)))
                    if isMeasuring {
                        row
                    } else {
                        row.id(MessagePresentationIdentity(channelID: message.channelID, messageID: message.id))
                    }
                }
            }
        }
        .environment(\.openURL, ExternalURLRouter.shared.action(inApp: actions?.openLink))
        .environment(\.openDiscordLink, actions?.openLink)
        .environment(\.gifFavorites, gifFavorites)
    }
}

private struct DaySeparator: View {
    var date: Date
    var body: some View {
        HStack(spacing: 10) {
            line
            Text(label).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary).fixedSize()
            line
        }
        .padding(.horizontal, LayoutMetrics.columnInset)
        .padding(.top, 24)
        .padding(.bottom, 8)
        .accessibilityElement(children: .combine)
    }
    private var line: some View { Rectangle().fill(.primary.opacity(0.1)).frame(height: 1) }
    private var label: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return LocalizedString.string("chat.row.today") }
        if calendar.isDateInYesterday(date) { return LocalizedString.string("chat.row.yesterday") }
        return RowTimeFormat.dayLabel(date)
    }
}

/// Memoized row date strings. Rows are rebuilt on every scroll, and `Date.formatted` is not
/// free, so each minute (hover time) and day (separator) is formatted once.
@MainActor enum RowTimeFormat {
    private static var times: [Int: String] = [:]
    private static var days: [Int: String] = [:]
    private static let limit = 2_048

    static func shortTime(_ date: Date) -> String {
        let bucket = Int((date.timeIntervalSinceReferenceDate / 60).rounded(.down))
        if let hit = times[bucket] { return hit }
        let value = date.localized(date: .omitted, time: .shortened)
        if times.count >= limit { times.removeAll(keepingCapacity: true) }
        times[bucket] = value
        return value
    }

    static func dayLabel(_ date: Date) -> String {
        let key = Int(date.timeIntervalSinceReferenceDate.rounded(.down))
        if let hit = days[key] { return hit }
        let value = date.formatted(.dateTime.weekday(.wide).month(.wide).day().year().locale(LocalizedString.locale))
        if days.count >= limit { days.removeAll(keepingCapacity: true) }
        days[key] = value
        return value
    }

    static func clear() {
        times.removeAll()
        days.removeAll()
    }
}

/// Shared between the VoiceOver rotor and the keyboard menu on the native table.
struct MessageRowQuickActions: View {
    let message: Message
    let context: RowContext
    let actions: RowActions?
    var beginKeyboardAction: ((RowActions.KeyboardDestination) -> Void)? = nil

    var body: some View {
        if message.delivery == .sent, let actions {
            if actions.canReply() { Button(LocalizedString.string("chat.row.reply")) { actions.reply(message) } }
            if let open = actions.openReplied(by: message) { Button(LocalizedString.string("chat.pins.jump"), action: open) }
            if let choose = actions.chooseReaction {
                Button(LocalizedString.string("chat.row.moreReactions")) {
                    beginKeyboardAction?(.reactions)
                    choose(message)
                }
            }
            if message.author.id == context.meID, message.isEditable(by: context.meID) {
                Button(LocalizedString.string("chat.row.edit")) {
                    beginKeyboardAction?(.edit)
                    actions.edit(message)
                }
            }
            if !message.content.isEmpty {
                Button(LocalizedString.string("menu.message.copyText")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(message.content, forType: .string)
                }
            }
        }
    }
}

private struct MessageRow: View {
    var message: Message
    var groupStart: Bool
    var context: RowContext
    var actions: RowActions?
    var components: MessageComponents
    var selectOptions: MessageSelectOptions = .none
    var isMeasuring: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    @State private var showsAuthor = false
    @State private var mentionedUser: MentionProfileTarget?
    /// Stays as it is when the card closes, which would otherwise jump on its way out.
    @State private var mentionPlace = PopoverAttachmentAnchor.rect(.bounds)
    @State private var hovering = false
    @State private var inlineEmoji: CustomEmoji?

    private var metrics: DensityMetrics { DensityMetrics(context.density) }
    private var editedID: Snowflake? { actions?.editing?.message?.id }
    private var isEdited: Bool { editedID == message.id }
    private var nameColor: Color {
        context.roleColors[message.author.id].map { Color.roleColor($0, for: colorScheme) } ?? .primary
    }

    /// The row's stack, built once per render. The measuring host gets no interactive
    /// modifiers and no actions; the thread and invite cards, which add height, still come
    /// from `cards` so the sizer measures what the row draws.
    private var stack: some View {
        VStack(alignment: .leading, spacing: 4) {
            if groupStart, let reply = message.reply {
                ReplyLine(reply: reply, context: context, avatar: metrics.avatar, open: isMeasuring ? nil : actions?.openReplied(by: message))
                    .accessibilityHidden(true)
            }
            HStack(alignment: .top, spacing: 12) {
                gutter
                VStack(alignment: .leading, spacing: 4) {
                    if groupStart { header.accessibilityHidden(true) }
                    let bodyView = MessageBody(message: message, context: context, actions: isMeasuring ? nil : actions,
                                               cards: actions, components: components, selectOptions: selectOptions)
                    if isMeasuring {
                        bodyView
                    } else {
                        bodyView
                            .coordinateSpace(.messageBody)
                            .environment(\.openMentionProfile, { id, place in
                                guard actions?.loadProfile != nil else { return }
                                mentionPlace = .rect(place.map { .rect($0) } ?? .bounds)
                                mentionedUser = MentionProfileTarget(id: id)
                            })
                            .popover(item: $mentionedUser, attachmentAnchor: mentionPlace) { target in
                                if let actions {
                                    MentionProfilePopover(id: target.id, actions: actions, developerMode: context.developerMode, canMessage: target.id != context.meID)
                                }
                            }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    var body: some View {
        if isMeasuring {
            stack
                .padding(.leading, LayoutMetrics.columnInset)
                .padding(.trailing, 24)
                .padding(.top, groupStart ? metrics.groupSpacing / 2 : metrics.rowVertical)
                .padding(.bottom, metrics.rowVertical)
                .padding(.top, groupStart ? metrics.groupSpacing / 2 : 0)
        } else {
            stack
            .padding(.leading, LayoutMetrics.columnInset)
            .padding(.trailing, 24)
            .padding(.top, groupStart ? metrics.groupSpacing / 2 : metrics.rowVertical)
            .padding(.bottom, metrics.rowVertical)
            .background {
                if isEdited {
                    Rectangle().fill(context.accent.color.opacity(0.12))
                        .overlay(alignment: .leading) { Rectangle().fill(context.accent.color).frame(width: 3) }
                } else if message.mentionsMe {
                    Rectangle().fill(Color.yellow.opacity(0.1))
                        .overlay(alignment: .leading) { Rectangle().fill(Color.yellow.opacity(0.8)).frame(width: 2) }
                } else if hovering {
                    Rectangle().fill(.primary.opacity(0.035))
                }
            }
            .padding(.top, groupStart ? metrics.groupSpacing / 2 : 0)
            .opacity(editedID == nil || isEdited ? 1 : 0.5)
            .paneMotion(value: editedID, duration: 0.15)
            .onHover { inside in
                hovering = inside
            }
            .simultaneousGesture(TapGesture().modifiers(.option).onEnded {
                // Option-click marks the message unread, like Discord's own client.
                if actions?.canMarkUnread(message) == true { actions?.markUnread?(message) }
            })
            .contextMenu {
                if message.delivery == .sent {
                    if let account = context.meID, let favorite = FavoriteGIF(messageContent: message.content, embeds: message.embeds) {
                        MessageGIFFavoriteButton(favorite, account: account, store: actions?.gifFavorites)
                    }
                    if !message.content.isEmpty {
                        Button(LocalizedString.string("menu.message.copyText"), systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(actions?.selectedText?(message) ?? message.content, forType: .string)
                        }
                    }
                    if let url = message.permalink(in: context.scope) {
                        Button(LocalizedString.string("chat.row.copyMessageLink"), systemImage: "link") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(url.absoluteString, forType: .string)
                        }
                    }
                    let emojiInMessage = MessageEmojiList.emoji(in: message)
                    if !emojiInMessage.isEmpty {
                        Menu(LocalizedString.string("chat.row.emojiDetails"), systemImage: "info.circle") {
                            ForEach(emojiInMessage, id: \.id) { emoji in
                                Button(":\(emoji.name):") { inlineEmoji = emoji }
                            }
                        }
                    }
                    Menu(LocalizedString.string("chat.row.react")) {
                        ForEach(["👍", "❤️", "😂", "🎉", "😮"], id: \.self) { emoji in
                            Button(emoji) { actions?.react?(message, Reaction(emoji: emoji, count: 0, me: false)) }
                        }
                        if let choose = actions?.chooseReaction {
                            Divider()
                            Button(LocalizedString.string("chat.row.moreReactions")) { choose(message) }
                        }
                    }.disabled(actions?.react == nil)
                    if let burst = actions?.reactBurst {
                        Menu(LocalizedString.string("chat.row.superReact"), systemImage: "sparkles") {
                            ForEach(["👍", "❤️", "😂", "🎉", "😮"], id: \.self) { emoji in
                                Button(emoji) { burst(message, Reaction(emoji: emoji, count: 0, me: false)) }
                            }
                            if let choose = actions?.chooseBurstReaction {
                                Divider()
                                Button(LocalizedString.string("chat.row.moreReactions")) { choose(message) }
                            }
                        }
                    }
                    Button(LocalizedString.string("chat.row.createThread"), systemImage: "number.square") { actions?.createThread?(message) }
                        .disabled(actions?.canCreateThread(message) != true)
                    Button(LocalizedString.string("chat.row.reply"), systemImage: "arrowshape.turn.up.left") { actions?.reply(message) }
                        .disabled(actions?.canReply() != true)
                        .help(actions == nil ? LocalizedString.string("chat.common.notAvailableInThisView") : "")
                    Button(message.pinned ? LocalizedString.string("chat.row.unpin") : LocalizedString.string("chat.row.pin"), systemImage: message.pinned ? "pin.slash" : "pin") {
                        actions?.pin?(message, !message.pinned)
                    }
                    .disabled(actions?.pin == nil || actions?.canPin(message) != true)
                    .help(actions?.pin == nil || actions?.canPin(message) != true ? LocalizedString.string("chat.common.notAvailableInThisView") : "")
                    if actions?.markUnread != nil {
                        Button(LocalizedString.string("chat.row.markUnread"), systemImage: "envelope.badge") { actions?.markUnread?(message) }
                            .disabled(actions?.canMarkUnread(message) != true)
                    }
                    Button(LocalizedString.string("chat.row.forward"), systemImage: "arrowshape.turn.up.right") { actions?.forward?(message) }
                        .disabled(actions == nil || actions?.canForward(message) != true)
                        .help(actions == nil ? LocalizedString.string("chat.common.notAvailableInThisView") : "")
                    if actions?.canPublish(message) == true {
                        Button(LocalizedString.string("chat.row.publish"), systemImage: "megaphone") { actions?.publish?(message) }
                            .disabled(message.isCrossposted || actions?.publish == nil)
                            .help(message.isCrossposted ? LocalizedString.string("chat.row.alreadyPublished") : LocalizedString.string("chat.row.publishHelp"))
                    }
                }
                if message.author.id == context.meID {
                    if message.isEditable(by: context.meID) {
                        Button(LocalizedString.string("chat.row.edit"), systemImage: "pencil") { actions?.edit(message) }
                        .disabled(actions == nil)
                        .help(actions == nil ? LocalizedString.string("chat.common.notAvailableInThisView") : "")
                    }
                    if message.delivery == .sent || message.delivery == .failed {
                        Button(LocalizedString.string("chat.common.deleteMessage"), systemImage: "trash", role: .destructive) { actions?.clickedDelete(message) }
                        .disabled(actions == nil)
                        .help(actions == nil ? LocalizedString.string("chat.common.notAvailableInThisView") : "")
                    }
                } else if message.delivery == .sent && actions?.canModerate(message) == true {
                    Button(LocalizedString.string("chat.common.deleteMessage"), systemImage: "trash", role: .destructive) { actions?.clickedDelete(message) }
                        .help(LocalizedString.string("chat.row.deleteOther"))
                }
                if message.delivery == .sent, message.author.id != context.meID, let report = actions?.report {
                    Button(LocalizedString.string("chat.row.report"), systemImage: "flag") { report(message) }
                }
                if context.developerMode {
                    Divider()
                    Button(LocalizedString.string("chat.row.copyMessageID"), systemImage: "number") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(String(message.id), forType: .string)
                    }
                }
            }
            .popover(item: $inlineEmoji) { EmojiDetailsCard(emoji: $0, animates: context.display.animatesEmoji) }
            .accessibilityElement(children: .contain)
            // Every accessibility client (Voice Control, Switch Control, tests) needs it,
            // not only VoiceOver; the announcement caches keep repeated reads cheap.
            .accessibilityLabel(announcement)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(LocalizedString.string("chat.row.openMenu"))
            .accessibilityActions { MessageRowQuickActions(message: message, context: context, actions: actions) }
        }
    }

    private var announcement: String {
        MessageAnnouncement.text(for: message, names: context.displayNames, components: components, showsEmbeds: context.display.showsEmbeds)
    }

    @ViewBuilder private var gutter: some View {
        if groupStart {
            if isMeasuring {
                Color.clear.frame(width: metrics.avatar, height: metrics.avatar)
            } else {
                UserProfileButton(user: message.author, size: metrics.avatar, developerMode: context.developerMode,
                                  animatesDecoration: context.display.playsGIFs,
                                  liveUser: actions?.liveAuthor.map { live in { live(message.author.id) } },
                                  loadProfile: actions?.loadProfile.map { load in { await load(message.author.id) } },
                                  note: actions?.note?(message.author.id),
                                  saveNote: actions?.saveNote.map { save in { await save(message.author.id, $0) } },
                                  loadBadges: actions?.loadBadges.map { load in { await load(message.author.id) } },
                                  loadProfileEffect: actions?.loadProfileEffect,
                                  sendMessage: message.author.id == context.meID ? nil
                                    : actions?.messageUser.map { send in { await send(message.author.id, $0) } },
                                  extras: actions?.profileExtras?(message.author.id), presented: $showsAuthor)
                    .handPointer()
                    .modifier(AuthorMenu(user: message.author, menu: actions?.userMenu))
            }
        } else {
            if isMeasuring {
                Color.clear.frame(width: metrics.avatar, height: 1)
            } else {
                if hovering {
                    Text(RowTimeFormat.shortTime(message.timestamp))
                        .font(.system(size: 10, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: metrics.avatar, alignment: .trailing)
                        .padding(.top, 3)
                        .accessibilityHidden(true)
                } else {
                    Color.clear.frame(width: metrics.avatar, height: 1)
                }
            }
        }
    }

    /// No nameplate here: Discord draws those in the member and conversation lists only.
    private var authorName: some View {
        StyledName(text: context.displayNames[message.author.id] ?? message.author.displayName,
                   style: message.author.shownNameStyle, fallback: nameColor)
            .font(context.type.text(size: 14.5, weight: .semibold))
    }

    private var header: some View {
        MessageHeaderLine {
            // VoiceOver has the avatar's button for the same card.
            authorName
                .onTapGesture { showsAuthor.toggle() }
                .handPointer(!isMeasuring)
                .modifier(AuthorMenu(user: message.author, menu: actions?.userMenu))
        } marks: {
            if message.author.isBot {
                Text(LocalizedString.string("chat.row.botBadge"))
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(context.accent.contrastingForeground)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4).fill(context.accent == .monochrome ? Color.primary.opacity(0.16) : context.accent.color))
            }
            if let tag = message.author.guildTag { GuildTagChip(tag: tag, interactive: !isMeasuring, source: actions?.tagSource) }
        } timestamp: {
            Text(timestampLabel)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
        }
    }

    private var timestampLabel: String {
        MessageAnnouncement.timestamp(message.timestamp)
    }
}

extension VerticalAlignment {
    /// The author name's baseline, set by the name alone so a header's marks cannot move it.
    private enum AuthorNameBaseline: AlignmentID {
        static func defaultValue(in d: ViewDimensions) -> CGFloat { d[.firstTextBaseline] }
    }
    static let authorNameBaseline = VerticalAlignment(AuthorNameBaseline.self)
}

/// A message header's first line: the author's name, its marks (bot badge, server tag)
/// centred on the name's line as Discord draws them, then the timestamp on the name's
/// baseline. Marks are not baseline-aligned: a badge image has no text baseline of its own,
/// so a baseline stack hung the server tag below the name.
struct MessageHeaderLine<Name: View, Marks: View, Timestamp: View>: View {
    @ViewBuilder var name: Name
    @ViewBuilder var marks: Marks
    @ViewBuilder var timestamp: Timestamp

    var body: some View {
        HStack(alignment: .authorNameBaseline, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                name.alignmentGuide(.authorNameBaseline) { $0[.firstTextBaseline] }
                marks
            }
            timestamp
        }
    }
}

private struct ReplyLine: View {
    var reply: ReplyPreview
    var context: RowContext
    var avatar: CGFloat
    /// Goes to the original message.
    var open: (() -> Void)?
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    var body: some View {
        let quoted: Color = open != nil && hovering ? .primary : .secondary
        HStack(spacing: 6) {
            // Curved connector from the avatar column to the replied message.
            ReplySpine()
                .stroke(.primary.opacity(0.25), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .frame(width: avatar / 2 + 4, height: 12)
                .padding(.leading, avatar / 2)
                .offset(y: 4)
            switch reply.state {
            case .present:
                AvatarView(user: reply.author, size: 16)
                Text("@" + (context.displayNames[reply.author.id] ?? reply.author.displayName))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(context.roleColors[reply.author.id].map { Color.roleColor($0, for: colorScheme) } ?? .primary)
                    .lineLimit(1)
                    .fixedSize()
                if reply.excerpt.isEmpty && reply.hasMedia {
                    Text(LocalizedString.string("chat.row.clickToSeeAttachment")).font(.system(size: 12.5).italic()).foregroundStyle(quoted).lineLimit(1)
                    Image(systemName: "photo").font(.system(size: 11)).foregroundStyle(quoted)
                } else {
                    Text(SpoilerParser.preview(reply.excerpt, mayBeTruncated: true).replacingOccurrences(of: "\n", with: " "))
                        .font(.system(size: 12.5))
                        .foregroundStyle(quoted)
                        .lineLimit(1)
                }
            case .deleted, .unknown:
                Image(systemName: "arrowshape.turn.up.left").font(.system(size: 10)).foregroundStyle(.tertiary)
                    .frame(width: 16, height: 16)
                Text(reply.state == .deleted ? LocalizedString.string("chat.row.originalDeleted") : LocalizedString.string("chat.row.originalUnavailable"))
                    .font(.system(size: 12.5).italic())
                    .foregroundStyle(quoted)
                    .lineLimit(1)
            }
        }
        .frame(height: 18)
        .contentShape(Rectangle())
        .onTapGesture { open?() }
        .allowsHitTesting(open != nil)
        .onHover { hovering = $0 }
        .pointerStyle(open == nil ? nil : .link)
        .help(open == nil ? "" : LocalizedString.string("chat.pins.jump"))
        .padding(.top, 2)
    }
}

private struct ReplySpine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + 6))
        path.addQuadCurve(to: CGPoint(x: rect.minX + 6, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return path
    }
}

private struct MessageBody: View {
    var message: Message
    var context: RowContext
    var actions: RowActions?
    /// Decides which thread and invite cards the body shows. Set in the measuring host too
    /// (where `actions` is nil): a card left out of the measurement would overflow the row.
    var cards: RowActions?
    var components: MessageComponents
    var selectOptions: MessageSelectOptions = .none

    var body: some View {
        let mentions = MessageContentRenderer.mentionTable(message)
        let accent = context.accent
        // A link stands in for its embed when embeds are turned off.
        let hidesContent = message.hideContent && context.display.showsEmbeds
        VStack(alignment: .leading, spacing: 6) {
            if message.usesComponentsV2 {
                ComponentsView(message: message, accent: accent, options: selectOptions, playsGIFs: context.display.playsGIFs, send: actions?.componentInteraction)
            } else {
                if message.tts && !hidesContent && !message.content.isEmpty {
                    Text(LocalizedString.string("chat.row.tts"))
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 3))
                        .accessibilityLabel(LocalizedString.string("chat.row.ttsSpoken"))
                }
                if !hidesContent && !message.content.isEmpty {
                    if let jumbo = MessageContentRenderer.jumbo(message.content, emoji: message.customEmoji) {
                        JumboEmoji(items: jumbo, animatesEmoji: context.display.animatesEmoji).accessibilityHidden(true)
                    } else if MessageContentRenderer.hasRelativeTimestamp(message.content) {
                        // A relative timestamp is worded against the current time, so the body
                        // is re-rendered once a minute instead of freezing at first paint.
                        TimelineView(.periodic(from: .now, by: 60)) { _ in
                            blocksView(mentions: mentions, accent: accent)
                        }
                    } else {
                        blocksView(mentions: mentions, accent: accent)
                    }
                }
                if !message.pendingUploadNames.isEmpty {
                    if message.delivery == .sending {
                        if let counts = message.uploadProgress?.counts, counts.total > 0 {
                            let detail = LocalizedString.string("chat.row.uploadBytes", counts.sent.localized, counts.total.localized)
                            ProgressView(value: Double(counts.sent), total: Double(counts.total)) {
                                HStack {
                                    Text(LocalizedString.string("chat.row.uploadingAttachments"))
                                    Text(detail).monospacedDigit().foregroundStyle(.secondary)
                                }
                            }
                            .controlSize(.small)
                            .accessibilityLabel(LocalizedString.string("chat.row.uploadingAttachments"))
                            .accessibilityValue(detail)
                        } else {
                            ProgressView(LocalizedString.string("chat.row.uploadingAttachments")).controlSize(.small)
                        }
                    }
                    ForEach(Array(message.pendingUploadNames.enumerated()), id: \.offset) { _, name in
                        Label(name, systemImage: "doc").font(.callout).foregroundStyle(.secondary)
                    }
                }
                if !message.attachments.isEmpty {
                    AttachmentsView(attachments: message.attachments,
                                    showsInlineMedia: context.display.showsInlineMedia,
                                    playsGIFs: context.display.playsGIFs)
                }
                if let info = cards?.threadCard?(message) {
                    ThreadCard(info: info) { actions?.openThread?(info.id) }
                }
                if cards?.invitePreview != nil, !hidesContent {
                    ForEach(InviteLinks.codes(in: message.content), id: \.self) { InviteCard(code: $0, actions: actions) }
                }
                if !message.stickers.isEmpty { StickersView(stickers: message.stickers, animatesEmoji: context.display.animatesEmoji) }
                if !message.embeds.isEmpty && context.display.showsEmbeds {
                    EmbedsView(embeds: message.embeds, playsGIFs: context.display.playsGIFs, sourceContent: message.content, mentions: mentions, emoji: message.customEmoji, accent: accent)
                }
            }
            // A Components v2 message draws its own action rows, so the parsed payload only
            // adds the rows a legacy message carries.
            if !components.isEmpty && !message.usesComponentsV2 {
                MessageComponentsView(components: components, message: message, options: selectOptions,
                                      send: actions?.componentInteraction)
            }
            if let poll = message.poll { PollMessageView(poll: poll, message: message, meID: context.meID, actions: actions) }
            if let forward = message.forward { ForwardedView(forward: forward, mentions: mentions, emoji: message.customEmoji, accent: accent, display: context.display) }
            if !message.reactions.isEmpty { ReactionsRow(reactions: message.reactions, accent: accent.color, onToggle: actions?.react == nil ? nil : { actions?.react?(message, $0) }, onToggleBurst: actions?.reactBurst == nil ? nil : { actions?.reactBurst?(message, $0) }, isPending: { actions?.reactionPending(message, $0) == true }, users: actions?.reactionUsers == nil ? nil : { reaction, after in await actions?.reactionUsers?(message, reaction, after) ?? [] }, me: context.meID) }
            if message.delivery == .failed, let nonce = message.nonce {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill")
                    Text(LocalizedString.string("chat.row.sendFailed"))
                    Button(LocalizedString.string("chat.common.retry")) { actions?.retry(nonce) }.buttonStyle(.link).handPointer(actions != nil)
                        .disabled(actions == nil)
                        .help(actions == nil ? LocalizedString.string("chat.common.notAvailableInThisView") : "")
                }
                .font(.system(size: 12))
                .foregroundStyle(.red)
            }
        }
    }

    private var editedSuffix: Text? {
        message.editedAt == nil ? nil : Text(LocalizedString.string("chat.row.editedSuffix")).font(.system(size: 10.5)).foregroundStyle(.secondary)
    }

    private func blocksView(mentions: [MentionRef], accent: AccentChoice) -> some View {
        MarkdownBlocks(blocks: MessageContentRenderer.blocks(message.content, mentions: mentions, emoji: message.customEmoji, accent: accent),
                       lineSpacing: DensityMetrics(context.density).lineSpacing, suffix: editedSuffix, dimmed: message.delivery == .sending)
            .tint(accent.color)
            .accessibilityHidden(!message.content.contains("<@"))
    }
}

/// Emoji-only message: 48 pt custom emoji (animated ones play) and large Unicode emoji.
/// One big custom emoji; clicking it opens its details.
private struct JumboCustomEmoji: View {
    var emoji: CustomEmoji
    var animates: Bool
    @State private var showing = false
    var body: some View {
        RemoteImage(request: emoji.url.map { MediaRequest(url: $0, maxPixel: 96, animated: emoji.animated && animates) }, fill: false, placeholder: .clear)
            .frame(width: 48, height: 48)
            .help(emoji.pluginNote.map { ":\(emoji.name): — \($0)" } ?? ":\(emoji.name):")
            .accessibilityLabel(emoji.name)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { showing = true }
            .contentShape(Rectangle())
            .onTapGesture { showing = true }
            .handPointer()
            .popover(isPresented: $showing) { EmojiDetailsCard(emoji: emoji, animates: animates) }
    }
}

private struct JumboEmoji: View {
    var items: [MessageContentRenderer.JumboItem]
    var animatesEmoji: Bool = true
    var body: some View {
        WrapLayout(spacing: 4, lineSpacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                switch item {
                case .custom(let emoji):
                    JumboCustomEmoji(emoji: emoji, animates: animatesEmoji)
                case .unicode(let text):
                    Text(text).font(.system(size: 40)).frame(height: 48)
                }
            }
        }
    }
}

/// Join, pin, boost and similar system messages: icon, templated text and time.
private struct SystemMessageRow: View {
    var message: Message
    var context: RowContext
    var actions: RowActions?
    @State private var member: MentionProfileTarget?
    @State private var memberPlace = PopoverAttachmentAnchor.rect(.bounds)
    @State private var drawn = DrawnText()
    private var metrics: DensityMetrics { DensityMetrics(context.density) }

    var body: some View {
        let text = SystemMessageNotice.text(message, names: context.displayNames, links: actions?.loadProfile != nil)
        let notice = Text(text)
            .font(.system(size: 14)).foregroundStyle(.secondary)
        let time = Text(message.timestamp.localized(date: .omitted, time: .shortened))
            .font(.system(size: 11)).foregroundStyle(.secondary)
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: metrics.avatar)
                .accessibilityHidden(true)
            Text("\(notice)  \(time)")
                .remembered(by: drawn)
                .environment(\.openURL, OpenURLAction { url in
                    for id in [message.author.id, message.systemRecipient?.id].compactMap({ $0 })
                        where url == SystemMessageNotice.profileURL(id) && actions?.loadProfile != nil {
                        memberPlace = .rect(drawn.place(of: url, in: text).map { .rect($0) } ?? .bounds)
                        member = MentionProfileTarget(id: id)
                        return .handled
                    }
                    return .discarded
                })
                .popover(item: $member, attachmentAnchor: memberPlace) { target in
                    if let actions { MentionProfilePopover(id: target.id, actions: actions, developerMode: context.developerMode, canMessage: target.id != context.meID) }
                }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, LayoutMetrics.columnInset)
        .padding(.trailing, 24)
        .padding(.vertical, metrics.rowVertical + 4)
    }
    private var symbol: String {
        switch message.kind {
        case 7: "arrow.right"
        case 6: "pin.fill"
        case 8, 9, 10, 11: "sparkles"
        case 1: "person.badge.plus"
        case 2: "person.badge.minus"
        case 3: "phone.fill"
        case 18: "number"
        default: "info.circle"
        }
    }
    private var tint: Color {
        switch message.kind {
        case 7, 1: .green
        case 2: .red
        case 8, 9, 10, 11: .pink
        default: .secondary
        }
    }
}

private struct PollMessageView: View {
    let poll: Poll
    let message: Message
    let meID: Snowflake?
    let actions: RowActions?
    private var vote: (@MainActor ([UInt64]) async throws -> Void)? {
        guard let action = actions?.pollVote else { return nil }
        return { ids in try await action(message, ids) }
    }
    private var end: (@MainActor () async throws -> Void)? {
        guard let action = actions?.pollEnd else { return nil }
        return { try await action(message) }
    }
    var body: some View {
        PollView(poll: poll, canEnd: message.author.id == meID, vote: vote, end: end)
    }
}


/// One of the common message actions, as the hover bar and the action wheel offer them. Each
/// mirrors a context-menu item and exists only when that action is available for the message.
struct MessageQuickAction: Identifiable {
    var id: String
    var symbol: String
    var isDestructive = false
    var perform: () -> Void
    /// A click in the bar, where Shift can change what it does. In the wheel Shift is always held.
    var click: (() -> Void)?
    var title: String { LocalizedString.string(id) }

    @MainActor static func available(for message: Message, context: RowContext, actions: RowActions) -> [MessageQuickAction] {
        func copy(_ string: String) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(string, forType: .string)
        }
        var result: [MessageQuickAction] = []
        if context.developerMode {
            result.append(.init(id: "chat.row.copyMessageID", symbol: "number") { copy(String(message.id)) })
        }
        if let url = message.permalink(in: context.scope) {
            result.append(.init(id: "chat.row.copyMessageLink", symbol: "link") { copy(url.absoluteString) })
        }
        if let createThread = actions.createThread, actions.canCreateThread(message) {
            result.append(.init(id: "chat.row.createThread", symbol: "number.square") { createThread(message) })
        }
        if let pin = actions.pin, actions.canPin(message) {
            result.append(.init(id: message.pinned ? "chat.row.unpin" : "chat.row.pin", symbol: message.pinned ? "pin.slash" : "pin") {
                pin(message, !message.pinned)
            })
        }
        if let choose = actions.chooseReaction {
            result.append(.init(id: "chat.row.addReaction", symbol: "face.smiling") { choose(message) })
        }
        if actions.canReply() {
            result.append(.init(id: "chat.row.reply", symbol: "arrowshape.turn.up.left") { actions.reply(message) })
        }
        if let forward = actions.forward, actions.canForward(message) {
            result.append(.init(id: "chat.row.forward", symbol: "arrowshape.turn.up.right") { forward(message) })
        }
        if message.author.id == context.meID, message.isEditable(by: context.meID) {
            result.append(.init(id: "chat.row.edit", symbol: "pencil") { actions.edit(message) })
        }
        if message.author.id == context.meID || actions.canModerate(message) {
            result.append(.init(id: "chat.common.deleteMessage", symbol: "trash", isDestructive: true, perform: { actions.delete(message) },
                                click: { actions.clickedDelete(message) }))
        }
        return result
    }
}

/// Discord's hover toolbar: the common message actions one click away.
struct MessageHoverBar: View {
    var message: Message
    var context: RowContext
    var actions: RowActions

    var body: some View {
        HStack(spacing: 2) {
            ForEach(MessageQuickAction.available(for: message, context: context, actions: actions)) { action in
                Button(role: action.isDestructive ? .destructive : nil, action: action.click ?? action.perform) {
                    Image(systemName: action.symbol)
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 26, height: 20)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless).handPointer()
                .foregroundStyle(action.isDestructive ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .help(action.title)
                .accessibilityLabel(action.title)
            }
        }
        .padding(2)
        .glassEffect(.regular, in: .capsule)
    }
}

/// Replaces the row's menu with the author's one over their avatar and name.
private struct AuthorMenu: ViewModifier {
    let user: User
    let menu: ((User) -> AnyView)?

    func body(content: Content) -> some View {
        if let menu {
            content.contextMenu { menu(user) }
        } else {
            content
        }
    }
}
