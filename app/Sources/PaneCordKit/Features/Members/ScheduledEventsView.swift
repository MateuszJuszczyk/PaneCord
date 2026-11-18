import SwiftUI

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
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Events").font(.headline)
                Spacer()
                Button("New Event", systemImage: "plus") { startCreating() }
                    .controlSize(.small)
                    .disabled(loading || editor != nil)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if loading {
                ProgressView("Loading events…").frame(maxWidth: .infinity, alignment: .center)
            } else if !showsList {
                Text(model.scheduledEventError ?? "This server has no scheduled events yet.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if model.scheduledEventError != nil {
                    Button("Try Again") { retry += 1 }.controlSize(.small)
                }
            } else {
                ScrollView {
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
                    Button("Try Again") { retry += 1 }.controlSize(.small)
                }
            }
        }
        .padding(16)
        .frame(width: 460)
        .task(id: retry) { await load() }
        .confirmationDialog(
            confirming.map { "Delete \($0.name)?" } ?? "Delete event?",
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible
        ) {
            if let event = confirming {
                Button("Delete", role: .destructive) { delete(event) }
            }
            Button("Cancel", role: .cancel) { confirming = nil }
        } message: {
            Text("Members lose their interest and the event disappears. This cannot be undone.")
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
            }
            Spacer(minLength: 0)
            Text(interested(event))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Menu {
                Button("Edit…", systemImage: "pencil") { beginEditing(event) }
                Divider()
                Button("Delete", systemImage: "trash", role: .destructive) { confirming = event }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(busy != nil || editor != nil)
            .help("Event actions")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func editorRow(_ draft: Editor) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Event name", text: Binding(
                get: { editor?.name ?? "" },
                set: { editor?.name = $0 }
            ))
            .textFieldStyle(.roundedBorder)
            TextField("Description", text: Binding(
                get: { editor?.description ?? "" },
                set: { editor?.description = $0 }
            ))
            .textFieldStyle(.roundedBorder)
            DatePicker("Starts", selection: Binding(
                get: { editor?.start ?? Date() },
                set: { editor?.start = $0 }
            ))
            .datePickerStyle(.compact)
            Toggle("Ends", isOn: Binding(
                get: { editor?.hasEnd ?? false },
                set: { editor?.hasEnd = $0 }
            ))
            .toggleStyle(.checkbox)
            if draft.hasEnd {
                DatePicker("Ends at", selection: Binding(
                    get: { editor?.end ?? Date() },
                    set: { editor?.end = $0 }
                ))
                .datePickerStyle(.compact)
            }
            Picker("Place", selection: Binding(
                get: { editor?.entityType ?? .voice },
                set: { editor?.entityType = $0 }
            )) {
                Text("Voice").tag(ScheduledEvent.EntityType.voice)
                Text("Stage").tag(ScheduledEvent.EntityType.stage)
                Text("External").tag(ScheduledEvent.EntityType.external)
            }
            .pickerStyle(.segmented)
            if draft.entityType == .external {
                TextField("Location", text: Binding(
                    get: { editor?.location ?? "" },
                    set: { editor?.location = $0 }
                ))
                .textFieldStyle(.roundedBorder)
            } else {
                Picker("Channel", selection: Binding(
                    get: { editor?.channel ?? voiceChannels.first?.id },
                    set: { editor?.channel = $0 }
                )) {
                    ForEach(voiceChannels) { channel in
                        Text(channel.name).tag(Optional(channel.id))
                    }
                }
                .pickerStyle(.menu)
            }
            HStack(spacing: 8) {
                Spacer()
                Button(saving ? "Saving…" : "Save") { save(draft) }
                    .controlSize(.small)
                    .disabled(saving || !canSave(draft))
                Button("Cancel") { editor = nil }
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
            ?? event.rawStart ?? "Time unknown"
        let place = event.entityType == .external
            ? event.location ?? "No location"
            : channelName(event.channelID) ?? "No channel"
        return "\(start) · \(place)"
    }

    private func interested(_ event: ScheduledEvent) -> String {
        event.interestedCount == 1 ? "1 interested" : "\(event.interestedCount) interested"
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
                        channel: event.channelID, location: event.location ?? "")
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
            location: external && !location.isEmpty ? location : nil)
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
