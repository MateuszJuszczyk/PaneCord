import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Guild scheduled events: one row per event with its status, start time, place and how
/// many members are interested. The inline editor creates and edits, and a delete asks
/// for confirmation first.
struct ScheduledEventsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var guild: Snowflake
    @State private var loading = true
    @State private var retry = 0
    @State private var busy: Snowflake?
    @State private var editor: Editor?
    @State private var saving = false
    @State private var confirming: ScheduledEvent?
    @State private var coverError: String?

    /// The inline editor's fields. A nil `event` means the draft is a new event.
    private struct Editor {
        var event: Snowflake?
        var name = ""
        var description = ""
        var start = Date()
        var hasEnd = false
        var end = Date()
        var entityType = ScheduledEvent.EntityType.voice
        var channel: Snowflake?
        var location = ""
        /// A new cover as a data URI, or nil to leave the existing one alone.
        var image: String?
        /// Clears the cover on save.
        var clearImage = false
        /// The cover the event already has, so the editor can show it before a replacement.
        var existingImage: URL?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(LocalizedString.string("members.events.title")).font(.headline)
                Spacer()
                Button(LocalizedString.string("members.events.newEvent"), systemImage: "plus") { startCreating() }
                    .controlSize(.small)
                    .disabled(loading || editor != nil)
                Button(LocalizedString.string("members.events.done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if loading {
                ProgressView(LocalizedString.string("members.events.loading")).frame(maxWidth: .infinity, alignment: .center)
            } else if !showsList {
                Text(model.scheduledEventError ?? LocalizedString.string("members.events.empty"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.scheduledEventError != nil {
                    Button(LocalizedString.string("members.events.tryAgain")) { retry += 1 }.controlSize(.small)
                }
            } else {
                SheetScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if let editor { editorRow(editor) }
                        ForEach(events) { event in
                            row(event)
                        }
                    }
                }
                .frame(height: 320)
            }
            if let error = model.scheduledEventError, showsList {
                HStack(spacing: 8) {
                    Text(error).font(.caption).foregroundStyle(.secondary)
                    Button(LocalizedString.string("members.events.tryAgain")) { retry += 1 }.controlSize(.small)
                }
            }
        }
        .padding(16)
        .frame(width: 460)
        .task(id: retry) { await load() }
        .confirmationDialog(
            confirming.map { LocalizedString.string("members.events.deleteTitle", $0.name) }
                ?? LocalizedString.string("members.events.deleteTitleFallback"),
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible
        ) {
            if let event = confirming {
                Button(LocalizedString.string("members.events.delete"), role: .destructive) { delete(event) }
            }
            Button(LocalizedString.string("members.events.cancel"), role: .cancel) { confirming = nil }
        } message: {
            Text(LocalizedString.string("members.events.deleteDetail"))
        }
    }

    private var events: [ScheduledEvent] { model.scheduledEventsByGuild[guild] ?? [] }

    /// The list is drawn while an event is being drafted, even with no events yet.
    private var showsList: Bool { !events.isEmpty || editor != nil }

    private var voiceChannels: [Channel] {
        (model.channelsByGuild[guild] ?? []).filter { $0.kind == .voice }.sorted { $0.position < $1.position }
    }

    private func row(_ event: ScheduledEvent) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(event.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                    badge(event.status.title)
                    badge(event.entityType.title)
                }
                Text(summary(event))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let rule = event.recurrenceRule {
                    Text(rule.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Text(interested(event))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Menu {
                Button(LocalizedString.string("members.events.edit"), systemImage: "pencil") { beginEditing(event) }
                if event.isRecurring {
                    Divider()
                    Button(LocalizedString.string("members.events.recurrence.cancel"), systemImage: "calendar.badge.minus") {
                        cancelOccurrence(event)
                    }
                    .disabled(busy != nil || editor != nil)
                    if let exception = event.cancelledOccurrences.last {
                        Button(LocalizedString.string("members.events.recurrence.restore"), systemImage: "calendar.badge.plus") {
                            restoreOccurrence(event, exception: exception)
                        }
                        .disabled(busy != nil || editor != nil)
                    }
                }
                Divider()
                Button(LocalizedString.string("members.events.delete"), systemImage: "trash", role: .destructive) { confirming = event }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(busy != nil || editor != nil)
            .help(LocalizedString.string("members.events.actions"))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func editorRow(_ draft: Editor) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(LocalizedString.string("members.events.nameField"), text: Binding(
                get: { editor?.name ?? "" },
                set: { editor?.name = $0 }
            ))
            .textFieldStyle(.roundedBorder)
            TextField(LocalizedString.string("members.events.descriptionField"), text: Binding(
                get: { editor?.description ?? "" },
                set: { editor?.description = $0 }
            ))
            .textFieldStyle(.roundedBorder)
            DatePicker(LocalizedString.string("members.events.startsField"), selection: Binding(
                get: { editor?.start ?? Date() },
                set: { editor?.start = $0 }
            ))
            .datePickerStyle(.compact)
            Toggle(LocalizedString.string("members.events.endsToggle"), isOn: Binding(
                get: { editor?.hasEnd ?? false },
                set: { editor?.hasEnd = $0 }
            ))
            .toggleStyle(.checkbox)
            if draft.hasEnd {
                DatePicker(LocalizedString.string("members.events.endsAtField"), selection: Binding(
                    get: { editor?.end ?? Date() },
                    set: { editor?.end = $0 }
                ))
                .datePickerStyle(.compact)
            }
            Picker(LocalizedString.string("members.events.placeField"), selection: Binding(
                get: { editor?.entityType ?? .voice },
                set: { editor?.entityType = $0 }
            )) {
                Text(LocalizedString.string("members.events.placeVoice")).tag(ScheduledEvent.EntityType.voice)
                Text(LocalizedString.string("members.events.placeStage")).tag(ScheduledEvent.EntityType.stage)
                Text(LocalizedString.string("members.events.placeExternal")).tag(ScheduledEvent.EntityType.external)
            }
            .pickerStyle(.segmented)
            if draft.entityType == .external {
                TextField(LocalizedString.string("members.events.locationField"), text: Binding(
                    get: { editor?.location ?? "" },
                    set: { editor?.location = $0 }
                ))
                .textFieldStyle(.roundedBorder)
            } else {
                Picker(LocalizedString.string("members.events.channelField"), selection: Binding(
                    get: { editor?.channel ?? voiceChannels.first?.id },
                    set: { editor?.channel = $0 }
                )) {
                    ForEach(voiceChannels) { channel in
                        Text(channel.name).tag(Optional(channel.id))
                    }
                }
                .pickerStyle(.menu)
            }
            coverRow(draft)
            if let coverError {
                Text(coverError).font(.caption).foregroundStyle(.red).lineLimit(2)
            }
            HStack(spacing: 8) {
                Spacer()
                Button(saving
                       ? LocalizedString.string("members.events.saving")
                       : LocalizedString.string("members.events.save")) { save(draft) }
                    .controlSize(.small)
                    .disabled(saving || !canSave(draft))
                Button(LocalizedString.string("members.events.cancel")) { editor = nil }
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(.quaternary))
    }

    /// The start time, then where the event happens. An unparseable timestamp shows raw.
    private func summary(_ event: ScheduledEvent) -> String {
        let start = event.start.map { $0.formatted(date: .abbreviated, time: .shortened) }
            ?? event.rawStart ?? LocalizedString.string("members.events.timeUnknown")
        let place = event.entityType == .external
            ? event.location ?? LocalizedString.string("members.events.noLocation")
            : channelName(event.channelID) ?? LocalizedString.string("members.events.noChannel")
        return LocalizedString.string("members.events.summary", start, place)
    }

    /// Cancels one occurrence of a recurring event. Discord's exception object names no
    /// occurrence when it is cancelled, so the client cannot say which one it took out; the
    /// list of exceptions is the only record.
    private func cancelOccurrence(_ event: ScheduledEvent) {
        busy = event.id
        Task {
            _ = await model.createScheduledEventException(event.id, start: nil, end: nil, isCanceled: true)
            busy = nil
        }
    }

    /// Drops one exception, which puts the occurrence back on its original schedule.
    private func restoreOccurrence(_ event: ScheduledEvent, exception: ScheduledEventException) {
        busy = event.id
        Task {
            _ = await model.deleteScheduledEventException(event.id, exception: exception.eventID)
            busy = nil
        }
    }

    private func interested(_ event: ScheduledEvent) -> String {
        event.interestedCount == 1
            ? LocalizedString.string("members.events.interested.one")
            : LocalizedString.string("members.events.interested.other", event.interestedCount)
    }

    private func channelName(_ id: Snowflake?) -> String? {
        guard let id else { return nil }
        return (model.channelsByGuild[guild] ?? []).first { $0.id == id }?.name
    }

    private func canSave(_ draft: Editor) -> Bool {
        guard !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if draft.entityType == .external {
            return !draft.location.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return draft.channel != nil || voiceChannels.first != nil
    }

    private func load() async {
        loading = true
        await model.loadScheduledEvents(guild: guild)
        if Task.isCancelled { return }
        loading = false
    }

    private func startCreating() {
        editor = Editor(start: Date().addingTimeInterval(3_600), channel: voiceChannels.first?.id)
    }

    private func beginEditing(_ event: ScheduledEvent) {
        editor = Editor(event: event.id, name: event.name, description: event.description ?? "",
                        start: event.start ?? Date(), hasEnd: event.end != nil,
                        end: event.end ?? event.start ?? Date(), entityType: event.entityType,
                        channel: event.channelID, location: event.location ?? "",
                        existingImage: event.imageURL)
    }

    /// The event's cover image: a thumbnail of what it has or what was picked, a button to
    /// pick a file, and a button to clear it. Discord takes a base64 data URI, so the file is
    /// read here rather than uploaded separately.
    @ViewBuilder private func coverRow(_ draft: Editor) -> some View {
        HStack(spacing: 8) {
            Text(LocalizedString.string("members.events.imageField"))
                .font(.caption).foregroundStyle(.secondary)
            if let picked = draft.image.flatMap(Self.previewImage) {
                Image(nsImage: picked).resizable().scaledToFill()
                    .frame(width: 44, height: 28).clipShape(RoundedRectangle(cornerRadius: 4))
            } else if let existing = draft.existingImage, !draft.clearImage {
                AsyncImage(url: existing) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    RoundedRectangle(cornerRadius: 4).fill(.quaternary)
                }
                .frame(width: 44, height: 28).clipShape(RoundedRectangle(cornerRadius: 4))
            } else {
                RoundedRectangle(cornerRadius: 4).fill(.quaternary)
                    .frame(width: 44, height: 28)
                    .overlay {
                        Image(systemName: "photo").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
            }
            Button(LocalizedString.string("members.events.imagePick")) { pickCover() }
                .controlSize(.small)
            if draft.image != nil || (draft.existingImage != nil && !draft.clearImage) {
                Button(LocalizedString.string("members.events.imageClear")) {
                    editor?.image = nil
                    editor?.clearImage = true
                }
                .controlSize(.small)
            }
            Spacer(minLength: 0)
        }
    }

    /// Reads one image file into the data URI Discord expects. A file that is not an image,
    /// or is too large to send, leaves the editor untouched and reports why.
    private func pickCover() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url), data.count <= Self.maxCoverBytes else {
            coverError = LocalizedString.string("members.events.imageTooLarge")
            return
        }
        let mime = url.pathExtension.lowercased() == "png" ? "png" : "jpeg"
        coverError = nil
        editor?.image = "data:image/\(mime);base64,\(data.base64EncodedString())"
        editor?.clearImage = false
    }

    /// Discord's ceiling for an event cover, in bytes.
    private static let maxCoverBytes = 10 * 1024 * 1024

    /// Decodes a data URI back into an image for the thumbnail, so the picker shows what was
    /// chosen without a round trip.
    private static func previewImage(_ dataURI: String) -> NSImage? {
        guard let comma = dataURI.firstIndex(of: ","),
              let data = Data(base64Encoded: String(dataURI[dataURI.index(after: comma)...]))
        else { return nil }
        return NSImage(data: data)
    }

    private func save(_ draft: Editor) {
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !saving else { return }
        let external = draft.entityType == .external
        let location = draft.location.trimmingCharacters(in: .whitespacesAndNewlines)
        let patch = ScheduledEventDraft(
            name: name,
            description: draft.description.isEmpty ? nil : draft.description,
            start: draft.start,
            end: draft.hasEnd ? draft.end : nil,
            entityType: draft.entityType,
            channelID: external ? nil : draft.channel ?? voiceChannels.first?.id,
            location: external && !location.isEmpty ? location : nil,
            image: draft.image, clearImage: draft.clearImage)
        saving = true
        Task {
            if let event = draft.event {
                await model.modifyScheduledEvent(event, draft: patch)
            } else {
                await model.createScheduledEvent(guild, draft: patch)
            }
            if !Task.isCancelled, model.scheduledEventError == nil { editor = nil }
            saving = false
        }
    }

    private func delete(_ event: ScheduledEvent) {
        confirming = nil
        busy = event.id
        Task {
            await model.deleteScheduledEvent(event.id)
            busy = nil
        }
    }
}
