import SwiftUI
import UniformTypeIdentifiers

struct StagedAttachmentView: View {
    var file: StagedAttachment
    var remove: () -> Void
    var setSpoiler: ((Bool) -> Void)?
    @State private var thumbnail: CGImage?

    private var type: UTType? {
        UTType(filenameExtension: (file.filename as NSString).pathExtension)
    }

    private var symbol: String {
        if type?.conforms(to: .image) == true { return "photo" }
        if type?.conforms(to: .movie) == true { return "film" }
        if type?.conforms(to: .audio) == true { return "waveform" }
        if type?.conforms(to: .archive) == true { return "doc.zipper" }
        if type?.conforms(to: .pdf) == true { return "doc.richtext" }
        return "doc"
    }

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let thumbnail {
                    Image(decorative: thumbnail, scale: 2).resizable().scaledToFill()
                        .blur(radius: file.isSpoiler ? 6 : 0)
                } else {
                    Image(systemName: symbol).foregroundStyle(.secondary)
                }
            }
            .frame(width: 30, height: 30)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.filename).lineLimit(1).truncationMode(.middle)
                Text(ByteCountFormatter.string(fromByteCount: Int64(file.data.count), countStyle: .file))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let setSpoiler {
                Button { setSpoiler(!file.isSpoiler) } label: {
                    Image(systemName: file.isSpoiler ? "eye.slash.fill" : "eye.slash")
                        .foregroundStyle(file.isSpoiler ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.borderless)
                .help(LocalizedString.string("chat.composer.markSpoiler"))
                .accessibilityLabel(LocalizedString.string("chat.composer.markSpoiler"))
                .accessibilityAddTraits(file.isSpoiler ? .isSelected : [])
            }
            Button(action: remove) { Image(systemName: "xmark.circle") }
                .buttonStyle(.borderless)
                .accessibilityLabel(LocalizedString.string("chat.composer.removeAttachment", file.filename))
        }
        .font(.caption)
        .padding(.horizontal, 14)
        .task(id: file.id) {
            thumbnail = nil
            guard type?.conforms(to: .image) == true else { return }
            let image = await MediaPipeline.shared.decode(file.data, maxPixel: 72, animated: false)
            if !Task.isCancelled { thumbnail = image?.first }
        }
    }
}
