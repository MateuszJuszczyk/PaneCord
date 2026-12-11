import SwiftUI

struct ScreenShareButton: View {
    let screen: ScreenCapture
    let voice: VoiceController
    let run: (@escaping @MainActor () async -> Void) -> Void
    var pillStyle = false

    private struct Call: Identifiable {
        let id: Snowflake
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
            } else if voice.canStartScreenShare, let channel = voice.channel {
                if screen.isRunning { voice.togglePreview(screen, for: .screen) }
                pickerCall = Call(id: channel)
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
            ScreenShareSourcePicker(screen: screen, allowedQualities: { await voice.allowedScreenQualities() }) {
                source, includeAudio, quality in
                run {
                    guard voice.channel == call.id, voice.canStartScreenShare, !voice.isSharingScreen,
                          screen.state == .idle else { return }
                    // The entitlement may have moved while the picker was
                    // open; re-check the choice instead of starting with a
                    // configuration the account no longer allows.
                    guard let quality = await voice.resolveScreenQualityForStart(quality),
                          !Task.isCancelled, voice.channel == call.id, voice.canStartScreenShare,
                          !voice.isSharingScreen, screen.state == .idle else { return }
                    quality.save()
                    let configuration = quality.encoderConfiguration(sourceSize: ScreenSourceSize.pixels(of: source))
                    screen.select(source.selectionKey)
                    guard screen.selectedID == source.selectionKey else { return }
                    await voice.setScreenEnabled(true, screen: screen, includeAudio: includeAudio,
                                                 configuration: configuration, quality: quality)
                }
            }
        }
        .onChange(of: voice.channel) { _, _ in pickerCall = nil }
        .onChange(of: voice.canStartScreenShare) { _, ready in
            if !ready { pickerCall = nil }
        }
    }

    private var isLoading: Bool {
        screen.state == .starting || screen.state == .requestingPermission
    }
}

private struct ScreenShareSourcePicker: View {
    @Environment(\.dismiss) private var dismiss
    let screen: ScreenCapture
    let allowedQualities: @MainActor () async -> [ScreenShareQuality]
    let confirm: (ScreenSource, Bool, ScreenShareQuality) -> Void

    @State private var selectionKey: String?
    @State private var includeAudio = false
    @State private var quality = ScreenShareQuality.load()
    @State private var allowed: [ScreenShareQuality] = [.standard]
    @State private var refreshGeneration = 0
    @State private var isLoading = true
    @State private var hasLoadedSources = false

    private var selectedSource: ScreenSource? {
        guard hasLoadedSources else { return nil }
        return screen.sources.first { $0.selectionKey == selectionKey }
    }

    private var sourceSelection: Binding<String?> {
        Binding(get: { selectionKey }, set: { key in
            guard key != selectionKey else { return }
            includeAudio = false
            selectionKey = key
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(LocalizedString.string("voice.panel.chooseScreen"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            pickerContent
                .frame(minHeight: 240)

            if !isLoading, screen.state == .idle, selectionKey != nil, selectedSource == nil {
                Text(LocalizedString.string("voice.screen.sourceUnavailable"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Toggle(LocalizedString.string(selectedSource?.kind == .window
                                         ? "voice.screen.picker.includeWindowAudio"
                                         : "voice.screen.picker.includeAudio"), isOn: $includeAudio)
                .disabled(isLoading || screen.state != .idle || selectedSource == nil)

            ScreenShareQualityRows(quality: $quality, allowed: allowed,
                                   offersSource: selectedSource?.kind != .window)

            HStack {
                Button(LocalizedString.string("common.refresh"), systemImage: "arrow.clockwise") {
                    isLoading = true
                    refreshGeneration += 1
                }
                .disabled(isLoading)
                Spacer()
                Button(LocalizedString.string("common.cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(LocalizedString.string("voice.screen.broadcast.start")) {
                    guard !isLoading, screen.state == .idle, let source = selectedSource else { return }
                    confirm(source, includeAudio, effectiveQuality(for: source))
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isLoading || screen.state != .idle || selectedSource == nil)
            }
        }
        .padding(20)
        .frame(minWidth: 420, idealWidth: 500, minHeight: 330, idealHeight: 420)
        .task {
            allowed = await allowedQualities()
            quality = ScreenShareQualityPolicy.resolve(quality, allowed: allowed)
        }
        .task(id: refreshGeneration) {
            let loaded = await screen.loadSourcesForPicker()
            guard !Task.isCancelled else { return }
            hasLoadedSources = loaded
            isLoading = false
        }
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
            List(selection: sourceSelection) {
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
            HStack(spacing: 12) {
                Picker(LocalizedString.string("voice.screen.quality.resolution"), selection: resolution) {
                    ForEach(ScreenShareResolution.allCases.filter { offersSource || $0 != .source }) { option in
                        Text(ScreenShareQuality(resolution: option, frameRate: 15).title)
                            .tag(option)
                            .selectionDisabled(!allowed.contains { $0.resolution == option })
                    }
                }
                .fixedSize()
                Picker(LocalizedString.string("voice.screen.quality.frameRate"), selection: frameRate) {
                    ForEach(ScreenShareQuality.frameRates, id: \.self) { rate in
                        Text(LocalizedString.string("voice.screen.quality.fps", rate))
                            .tag(rate)
                            .selectionDisabled(!allowed.contains(ScreenShareQuality(resolution: quality.resolution,
                                                                                     frameRate: rate)))
                    }
                }
                .fixedSize()
            }
            if allowed.count < ScreenShareQuality.all.count {
                Text(LocalizedString.string("voice.screen.quality.locked"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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
