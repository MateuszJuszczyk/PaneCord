import SwiftUI

struct ScreenShareButton: View {
    let screen: ScreenCapture
    let voice: VoiceController
    let run: (@escaping @MainActor () async -> Void) -> Void
    var pillStyle = false

    private struct Call: Identifiable {
        let id: Snowflake
        let access: VoiceController.VideoAccess

        @MainActor func isCurrent(in voice: VoiceController) -> Bool {
            voice.channel == id && voice.canStartScreenShare && !voice.isSharingScreen && voice.mayPublish(access)
        }
    }

    @State private var pickerCall: Call?
    @State private var hovering = false

    private var isDisabled: Bool {
        voice.isScreenShareClosing
            || (!voice.isSharingScreen && (!voice.canStartScreenShare || isLoading))
    }

    var body: some View {
        let titleKey = if voice.isScreenShareClosing {
            "voice.screen.broadcast.closing"
        } else if voice.isSharingScreen {
            "voice.screen.broadcast.stop"
        } else {
            "voice.screen.broadcast.start"
        }
        let title = LocalizedString.string(titleKey)
        let symbol = voice.isSharingScreen ? "rectangle.fill.on.rectangle.fill" : "rectangle.on.rectangle"
        Button {
            if voice.isSharingScreen {
                voice.stopScreenShare()
            } else if voice.canStartScreenShare, let channel = voice.channel,
                      let access = voice.videoAccess, voice.mayPublish(access) {
                if screen.isRunning { voice.togglePreview(screen, for: .screen) }
                pickerCall = Call(id: channel, access: access)
            }
        } label: {
            if pillStyle {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(voice.isSharingScreen ? Color.white : Color.primary)
                    .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(voice.isSharingScreen
                                  ? Color.green
                                  : Color.primary.opacity(hovering && !isDisabled ? 0.16 : 0.10))
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .opacity(isDisabled ? 0.38 : 1)
            } else {
                Label(title, systemImage: symbol)
                    .labelStyle(.iconOnly)
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(title)
        .accessibilityLabel(title)
        .disabled(isDisabled)
        .sheet(item: $pickerCall) { call in
            ScreenShareSourcePicker(screen: screen, whileAllowed: { call.isCurrent(in: voice) },
                                    allowedQualities: { await voice.allowedScreenQualities() }) {
                source, includeAudio, quality in
                run {
                    guard call.isCurrent(in: voice), screen.state == .idle else { return }
                    // The entitlement may have moved while the picker was
                    // open; re-check the choice instead of starting with a
                    // configuration the account no longer allows.
                    guard let quality = await voice.resolveScreenQualityForStart(quality),
                          !Task.isCancelled, call.isCurrent(in: voice), screen.state == .idle else { return }
                    quality.save()
                    let configuration = quality.encoderConfiguration(sourceSize: ScreenSourceSize.pixels(of: source))
                    screen.select(source.selectionKey)
                    guard screen.selectedID == source.selectionKey else { return }
                    await voice.setScreenEnabled(true, screen: screen, includeAudio: includeAudio,
                                                 configuration: configuration, quality: quality)
                }
            }
        }
        .onChange(of: voice.videoAccess) { _, _ in pickerCall = nil }
        .onChange(of: voice.channel) { _, _ in pickerCall = nil }
        .onChange(of: voice.isSharingScreen) { _, sharing in
            if sharing { pickerCall = nil }
        }
        .onChange(of: voice.canStartScreenShare) { _, ready in
            if !ready { pickerCall = nil }
        }
    }

    private var isLoading: Bool {
        screen.state == .starting || screen.state == .requestingPermission
    }
}

/// Audio consent belongs to one explicit choice in one list of sources.
struct ScreenPickerSelection {
    var key: String? {
        didSet {
            guard key != oldValue else { return }
            includeAudio = false
            previousKey = nil
        }
    }
    var includeAudio = false
    private var previousKey: String?

    func source(in sources: [ScreenSource]) -> ScreenSource? {
        guard let key else { return nil }
        return sources.first { $0.selectionKey == key }
    }

    mutating func invalidate() {
        let oldKey = key
        key = nil
        previousKey = oldKey
    }

    func sourceDisappeared(from sources: [ScreenSource]) -> Bool {
        guard let previousKey else { return false }
        return !sources.contains { $0.selectionKey == previousKey }
    }
}

private struct ScreenShareSourcePicker: View {
    @Environment(\.dismiss) private var dismiss
    let screen: ScreenCapture
    let whileAllowed: @MainActor () -> Bool
    let allowedQualities: @MainActor () async -> [ScreenShareQuality]
    let confirm: (ScreenSource, Bool, ScreenShareQuality) -> Void

    @State private var selection = ScreenPickerSelection()
    @State private var quality = ScreenShareQuality.load()
    @State private var allowed: [ScreenShareQuality] = []
    @State private var refreshGeneration = 0
    @State private var isLoading = true
    @State private var hasLoadedSources = false

    private var selectedSource: ScreenSource? {
        guard !isLoading, hasLoadedSources, screen.state == .idle else { return nil }
        return selection.source(in: screen.sources)
    }

    private var canStart: Bool {
        selectedSource != nil && !allowed.isEmpty && whileAllowed()
    }

    private var displayedQuality: Binding<ScreenShareQuality> {
        Binding(get: {
            guard let source = selectedSource else { return quality }
            return effectiveQuality(for: source)
        }, set: { quality = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(LocalizedString.string("voice.panel.chooseScreen"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            pickerContent
                .frame(minHeight: 110, idealHeight: 240)

            if !isLoading, hasLoadedSources, selection.sourceDisappeared(from: screen.sources) {
                Text(LocalizedString.string("voice.screen.sourceUnavailable"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Toggle(LocalizedString.string(selectedSource?.kind == .window
                                         ? "voice.screen.picker.includeWindowAudio"
                                         : "voice.screen.picker.includeAudio"), isOn: $selection.includeAudio)
                .disabled(selectedSource == nil)

            ScreenShareQualityRows(quality: displayedQuality, allowed: allowed,
                                   offersSource: selectedSource?.kind != .window)
                .disabled(allowed.isEmpty)

            HStack {
                ViewThatFits(in: .horizontal) {
                    refreshButton
                    refreshButton.labelStyle(.iconOnly)
                }
                Spacer()
                Button(LocalizedString.string("common.cancel")) {
                    screen.dismissSourceList()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button(LocalizedString.string("voice.screen.broadcast.start")) {
                    guard canStart, let source = selectedSource else { return }
                    confirm(source, selection.includeAudio, effectiveQuality(for: source))
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canStart)
            }
        }
        .padding(20)
        .frame(minWidth: 340, idealWidth: 500, minHeight: 330, idealHeight: 420)
        .task {
            let options = await allowedQualities()
            guard !Task.isCancelled, whileAllowed() else { return }
            allowed = options
            quality = ScreenShareQualityPolicy.resolve(quality, allowed: options)
        }
        .onDisappear { screen.dismissSourceList() }
        .onChange(of: screen.sources) { _, sources in
            if selection.key != nil, selection.source(in: sources) == nil { selection.invalidate() }
        }
        .task(id: refreshGeneration) {
            let loaded = await screen.loadSourcesForPicker(whileAllowed: whileAllowed)
            guard !Task.isCancelled else { return }
            guard whileAllowed() else { dismiss(); return }
            hasLoadedSources = loaded
            isLoading = false
        }
    }

    private var refreshButton: some View {
        Button(LocalizedString.string("common.refresh"), systemImage: "arrow.clockwise") {
            selection.invalidate()
            isLoading = true
            refreshGeneration += 1
        }
        .disabled(isLoading)
        .help(LocalizedString.string("common.refresh"))
    }

    /// A window has no native size before capture, so Source falls back to 1080p for it.
    private func effectiveQuality(for source: ScreenSource) -> ScreenShareQuality {
        guard source.kind == .window, quality.resolution == .source else { return quality }
        return ScreenShareQualityPolicy.resolve(ScreenShareQuality(resolution: .p1080, frameRate: quality.frameRate),
                                                allowed: allowed)
    }

    @ViewBuilder private var pickerContent: some View {
        if screen.state == .requestingPermission {
            ProgressView(LocalizedString.string("voice.screen.picker.permission"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isLoading {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if screen.state == .denied {
            ContentUnavailableView(LocalizedString.string("voice.screen.picker.denied"), systemImage: "lock.display")
        } else if case .failed(let message) = screen.state {
            ContentUnavailableView(message, systemImage: "exclamationmark.triangle")
        } else if !hasLoadedSources || screen.sources.isEmpty {
            ContentUnavailableView(LocalizedString.string("voice.screen.picker.empty"), systemImage: "display")
        } else {
            List(selection: $selection.key) {
                sourceSection(screen.sources.filter { $0.kind == .display },
                              title: LocalizedString.string("voice.screen.picker.displays"), symbol: "display")
                sourceSection(screen.sources.filter { $0.kind == .window },
                              title: LocalizedString.string("voice.screen.picker.windows"), symbol: "macwindow")
            }
            .listStyle(.inset)
            .accessibilityLabel(LocalizedString.string("voice.panel.chooseScreen"))
        }
    }

    @ViewBuilder private func sourceSection(_ sources: [ScreenSource], title: String, symbol: String) -> some View {
        if !sources.isEmpty {
            Section(title) {
                ForEach(sources, id: \.selectionKey) { source in
                    Label(source.name, systemImage: symbol)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(source.name)
                        .tag(source.selectionKey)
                }
            }
        }
    }
}

/// Resolution and frame rate for a Go Live stream. Presets the account cannot use stay visible
/// but disabled, with a note on what unlocks them.
private struct ScreenShareQualityRows: View {
    @Binding var quality: ScreenShareQuality
    let allowed: [ScreenShareQuality]
    let offersSource: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { pickers }
                VStack(alignment: .leading, spacing: 6) { pickers }
            }
            if allowed.count < ScreenShareQuality.all.count {
                Text(LocalizedString.string("voice.screen.quality.locked"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var pickers: some View {
        Picker(LocalizedString.string("voice.screen.quality.resolution"), selection: resolution) {
            ForEach(ScreenShareResolution.allCases.filter { offersSource || $0 != .source }) { option in
                Text(ScreenShareQuality(resolution: option, frameRate: 15).title)
                    .tag(option)
                    .selectionDisabled(!allowed.contains { $0.resolution == option })
            }
        }
        Picker(LocalizedString.string("voice.screen.quality.frameRate"), selection: frameRate) {
            ForEach(ScreenShareQuality.frameRates, id: \.self) { rate in
                Text(LocalizedString.string("voice.screen.quality.fps", rate))
                    .tag(rate)
                    .selectionDisabled(!allowed.contains(ScreenShareQuality(resolution: quality.resolution,
                                                                             frameRate: rate)))
            }
        }
    }

    /// Choosing a resolution keeps the frame rate when allowed, else the best one it allows.
    private var resolution: Binding<ScreenShareResolution> {
        Binding(get: { quality.resolution }, set: { value in
            quality = ScreenShareQualityPolicy.resolve(ScreenShareQuality(resolution: value, frameRate: quality.frameRate),
                                                       allowed: allowed.filter { $0.resolution == value })
        })
    }

    private var frameRate: Binding<Int> {
        Binding(get: { quality.frameRate }, set: { value in
            let candidate = ScreenShareQuality(resolution: quality.resolution, frameRate: value)
            if allowed.contains(candidate) { quality = candidate }
        })
    }
}
