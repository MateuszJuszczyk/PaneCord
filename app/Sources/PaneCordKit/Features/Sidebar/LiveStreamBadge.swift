import SwiftUI

/// The red LIVE pill a voice channel shows while someone streams in it. Hovering it opens a
/// thumbnail of the stream.
struct LiveStreamBadge: View {
    @Environment(AppModel.self) private var model
    let streams: [ChannelLiveStream]
    @State private var showsPreview = false
    @State private var hoverTask: Task<Void, Never>?

    var body: some View {
        Text(LocalizedString.string("voice.live.badge"))
            .font(.system(size: 9, weight: .heavy))
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .frame(height: 15)
            .background(.red, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .onHover { inside in
                hoverTask?.cancel()
                if inside {
                    // A short delay keeps a pointer sweeping down the list from flashing popovers.
                    hoverTask = Task {
                        try? await Task.sleep(for: .milliseconds(350))
                        if !Task.isCancelled { showsPreview = true }
                    }
                } else {
                    showsPreview = false
                }
            }
            .popover(isPresented: $showsPreview, arrowEdge: .trailing) {
                LiveStreamPreviewCard(streams: streams)
            }
            .accessibilityLabel(LocalizedString.string("voice.live.accessibility", streams.count))
    }
}

/// A thumbnail of the first stream, with its sharer's name. The frame is reserved at its final
/// 16:9 size, so the card does not resize when the image arrives.
private struct LiveStreamPreviewCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let streams: [ChannelLiveStream]
    @State private var url: URL?
    @State private var finished = false

    private static let size = CGSize(width: 256, height: 144)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                Rectangle().fill(.quaternary)
                if let url {
                    AsyncImage(url: url, transaction: Transaction(animation: reduceMotion ? nil : .easeOut(duration: 0.2))) { phase in
                        if let image = phase.image {
                            image.resizable().aspectRatio(contentMode: .fill).transition(.opacity)
                        } else if phase.error != nil {
                            unavailable
                        }
                    }
                } else if finished {
                    unavailable
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            if let first = streams.first {
                Text(LocalizedString.string(streams.count > 1 ? "voice.live.streamingMore" : "voice.live.streaming",
                                            name(first.user), streams.count - 1))
                    .font(.callout)
                    .lineLimit(1)
            }
        }
        .padding(10)
        .task(id: streams.first?.key) {
            guard let key = streams.first?.key else { return }
            url = await model.streamPreview(key: key)
            finished = true
        }
    }

    private var unavailable: some View {
        Label(LocalizedString.string("voice.live.noPreview"), systemImage: "video.slash")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func name(_ user: Snowflake) -> String {
        model.member(user)?.displayName ?? model.knownUser(user)?.displayName ?? String(user)
    }
}
