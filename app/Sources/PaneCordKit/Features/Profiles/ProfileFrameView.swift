import SwiftUI

extension ProfileFrame {
    /// Rails are hidden on a card at least this wide for its height when marked responsive.
    static let railMinimumAspect: CGFloat = 0.625
    private static let maximumBorderTiles = 32

    /// The artwork of one layer.
    func artworkURL(_ layer: ProfileFrameLayer) -> URL? {
        URL(string: "https://cdn.discordapp.com/media/v1/collectibles-shop/\(sku)/\(layer.id)/static")
    }

    /// Where one layer of `image` size goes, in the coordinates of a `card` whose origin is its
    /// top leading corner. Staples overflow the card; rails and borders stay within its height.
    func placements(_ layer: ProfileFrameLayer, card: CGSize, image: CGSize) -> [CGRect] {
        guard card.width > 0, card.height > 0, image.width > 0, image.height > 0 else { return [] }
        if layer.kind == .rail, layer.isResponsive, card.width / card.height >= Self.railMinimumAspect { return [] }
        let over = overflow(forWidth: card.width)
        let width = card.width + 2 * over.side
        let height = width * image.height / image.width
        let at: (CGFloat) -> CGRect = { CGRect(x: -over.side, y: $0, width: width, height: height) }
        switch layer.kind {
        case .staple:
            return [at(layer.anchor == .bottom ? card.height + over.bottom - height : -over.top)]
        case .rail:
            switch layer.anchor {
            case .top: return [at(0)]
            case .center: return [at((card.height - height) / 2)]
            case .bottom: return [at(card.height - height)]
            }
        case .border:
            let tiles = min(Int((card.height / height).rounded(.up)), Self.maximumBorderTiles)
            return (0..<tiles).map { at(CGFloat($0) * height) }
        }
    }
}

/// One side of a profile frame: the layers behind the card, or the ones that cover it. Draws
/// nothing that can take a click, and nothing for VoiceOver.
struct ProfileFrameDecoration: View {
    var frame: ProfileFrame
    var front: Bool

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                ForEach(front ? frame.frontLayers : frame.backLayers, id: \.id) { layer in
                    ProfileFrameLayerView(frame: frame, layer: layer, card: proxy.size)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct ProfileFrameLayerView: View {
    var frame: ProfileFrame
    var layer: ProfileFrameLayer
    var card: CGSize
    @State private var image: DecodedImage?

    var body: some View {
        let request = frame.artworkURL(layer).map { MediaRequest(url: $0, maxPixel: 1024, animated: false) }
        let loaded = request.flatMap { MediaPipeline.shared.cached($0) } ?? image
        ZStack(alignment: .topLeading) {
            if let loaded {
                ForEach(Array(frame.placements(layer, card: card, image: loaded.pixelSize).enumerated()),
                        id: \.offset) { _, rect in
                    Image(loaded.first, scale: 1, label: Text(verbatim: ""))
                        .resizable()
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                }
            }
        }
        .frame(width: card.width, height: card.height, alignment: .topLeading)
        // Rails and borders stay inside the card's height; staples may overflow it.
        .clipShape(FrameClip(clipsHeight: layer.kind != .staple, side: frame.overflow(forWidth: card.width).side))
        .task(id: request) {
            guard let request, MediaPipeline.shared.cached(request) == nil else { return }
            let result = await MediaPipeline.shared.image(request)
            if !Task.isCancelled { image = result }
        }
    }
}

private struct FrameClip: Shape {
    var clipsHeight: Bool
    var side: CGFloat
    func path(in rect: CGRect) -> Path {
        let vertical: CGFloat = clipsHeight ? 0 : rect.height
        return Path(CGRect(x: rect.minX - side, y: rect.minY - vertical,
                           width: rect.width + 2 * side, height: rect.height + 2 * vertical))
    }
}
