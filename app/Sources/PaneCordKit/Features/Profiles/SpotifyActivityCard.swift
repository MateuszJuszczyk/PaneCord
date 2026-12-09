import SwiftUI

/// A Listening to Spotify presence: album art, track, artist, album and how far the track is.
struct SpotifyActivityCard: View {
    var activity: RichActivity

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(LocalizedString.string("activity.spotify.title"), systemImage: "music.note")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 10) {
                art
                VStack(alignment: .leading, spacing: 2) {
                    if let track = activity.details, !track.isEmpty {
                        Text(track).font(.callout.weight(.semibold)).lineLimit(2)
                    }
                    if let artists = Self.artists(activity.state) {
                        Text(LocalizedString.string("activity.spotify.by", artists))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if let album = activity.largeText, !album.isEmpty {
                        Text(LocalizedString.string("activity.spotify.on", album))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            if let start = activity.start, let end = activity.end, end > start {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    progress(now: context.date, length: end.timeIntervalSince(start), start: start)
                }
            }
            if let url = activity.spotifyTrackURL {
                Link(LocalizedString.string("activity.spotify.open"), destination: url).font(.caption)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var art: some View {
        Group {
            if let url = activity.largeImage {
                MediaImage(url: url, size: 56, initials: "")
            } else {
                Rectangle().fill(.primary.opacity(0.08))
                    .overlay { Image(systemName: "music.note").foregroundStyle(.secondary) }
            }
        }
        .frame(width: 56, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityHidden(true)
    }

    private func progress(now: Date, length: TimeInterval, start: Date) -> some View {
        let elapsed = min(length, max(0, now.timeIntervalSince(start)))
        return VStack(spacing: 2) {
            ProgressView(value: activity.progress(at: now) ?? 0)
                .accessibilityLabel(LocalizedString.string("activity.spotify.progress"))
                .accessibilityValue("\(Self.clock(elapsed)) / \(Self.clock(length))")
            HStack {
                Text(Self.clock(elapsed))
                Spacer()
                Text(Self.clock(length))
            }
            .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
    }

    /// Spotify sends several artists separated by semicolons.
    nonisolated static func artists(_ state: String?) -> String? {
        let names = (state ?? "").split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    nonisolated static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
