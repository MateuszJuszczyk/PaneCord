import CoreGraphics
import Foundation

/// A Lottie animation drawn with Core Graphics. It knows the part of the format that Discord's own
/// stickers are made of: shape, null and nested layers, parents, masks and mattes, fills,
/// strokes, gradients, trimmed and merged paths. Text, images, effects and expressions are left out.
///
/// The file comes from the network, so every size in it is bounded.
final class LottieAnimation: Sendable {
    let size: CGSize
    /// Seconds one picture stays, and how many there are. Drawn at no more than about 30 a second.
    let delay: Double
    let count: Int
    private let firstFrame: Double
    private let step: Double
    private let main: LottieComposition
    private let nested: [String: LottieComposition]

    private static let maxFrames = 1800
    /// Several times the largest of Discord's stickers.
    private static let maxBytes = 4 << 20
    /// How many layers one picture may take, all nested ones included.
    private static let maxLayers = 2000

    init?(_ data: Data) {
        guard data.count <= Self.maxBytes, data.first(where: { ![0x20, 0x09, 0x0A, 0x0D].contains($0) }) == UInt8(ascii: "{"),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let layers = root["layers"] as? [[String: Any]],
              let width = lottieNumber(root["w"]), let height = lottieNumber(root["h"]), (1...4096).contains(width), (1...4096).contains(height),
              let rate = lottieNumber(root["fr"]), (1...240).contains(rate),
              let first = lottieNumber(root["ip"]), let last = lottieNumber(root["op"]), last > first else { return nil }
        size = CGSize(width: width, height: height)
        firstFrame = first
        step = max(1, (rate / 30).rounded())
        delay = step / rate
        count = Int(min(Double(Self.maxFrames), max(1, (last - first) / step)))
        main = LottieComposition(layers)
        var nested: [String: LottieComposition] = [:]
        for asset in root["assets"] as? [[String: Any]] ?? [] {
            if let id = asset["id"] as? String, let layers = asset["layers"] as? [[String: Any]] { nested[id] = LottieComposition(layers) }
        }
        self.nested = nested
    }

    /// One picture, whose longer side has `pixels`.
    func image(at index: Int, pixels: Int) -> CGImage? {
        let scale = CGFloat(pixels) / max(size.width, size.height)
        let width = max(1, Int((size.width * scale).rounded())), height = max(1, Int((size.height * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Lottie counts from the top.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        var left = Self.maxLayers
        draw(main, at: firstFrame + Double(index) * step, in: context, depth: 0, left: &left)
        return context.makeImage()
    }

    // MARK: Layers

    private func draw(_ composition: LottieComposition, at frame: Double, in context: CGContext, depth: Int, left: inout Int) {
        // The first layer of the list is on top.
        for index in composition.layers.indices.reversed() where !composition.layers[index].isMatte {
            draw(index, of: composition, at: frame, in: context, depth: depth, left: &left)
        }
    }

    private func draw(_ index: Int, of composition: LottieComposition, at frame: Double, in context: CGContext, depth: Int, left: inout Int) {
        let layer = composition.layers[index]
        // Nested compositions and mattes of mattes.
        guard left > 0, depth < 16, layer.isShown(at: frame) else { return }
        left -= 1
        let opacity = layer.transform.opacity(at: frame)
        guard opacity > 0 else { return }
        let paints: [LottiePaintedShape]
        let inner: LottieComposition?
        switch layer.content {
        case .shapes(let items):
            paints = LottieShapes.resolve(items, at: frame)
            inner = nil
            if paints.isEmpty { return }
        case .nested(let id):
            guard let found = nested[id] else { return }
            paints = []
            inner = found
        case .none: return
        }
        // The layer above lends its shape to this one.
        let matte = layer.matte == nil || index == 0 ? nil : index - 1
        if layer.matte == .inside, let matte, !composition.layers[matte].isShown(at: frame) { return }

        context.saveGState()
        defer { context.restoreGState() }
        if layer.multiplies { context.setBlendMode(.multiply) }
        context.setAlpha(opacity)
        // Layers whose parts overlap fade, and are cut out, as one picture.
        let isGroup = matte != nil || layer.multiplies || opacity < 1 && (inner != nil || paints.count > 1)
        if isGroup { context.beginTransparencyLayer(auxiliaryInfo: nil) }
        context.saveGState()
        context.concatenate(composition.matrix(of: index, at: frame))
        for mask in layer.masks { mask.clip(context, at: frame) }
        if let inner {
            context.clip(to: CGRect(origin: .zero, size: layer.size))
            draw(inner, at: (frame - layer.start) / layer.stretch, in: context, depth: depth + 1, left: &left)
        } else {
            for paint in paints.reversed() { paint.draw(in: context) }
        }
        context.restoreGState()
        if let matte {
            context.setBlendMode(layer.matte == .inside ? .destinationIn : .destinationOut)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            draw(matte, of: composition, at: frame, in: context, depth: depth + 1, left: &left)
            context.endTransparencyLayer()
        }
        if isGroup { context.endTransparencyLayer() }
    }
}

private func lottieNumber(_ value: Any?) -> Double? {
    guard let number = (value as? NSNumber)?.doubleValue, number.isFinite else { return nil }
    return number
}

private func lottieNumbers(_ value: Any?) -> [Double]? {
    if let list = value as? [Any] {
        let numbers = list.compactMap(lottieNumber)
        return numbers.count == list.count ? numbers : nil
    }
    return lottieNumber(value).map { [$0] }
}

private struct LottieComposition: Sendable {
    let layers: [LottieLayer]
    private let places: [Int: Int]

    init(_ layers: [[String: Any]]) {
        self.layers = layers.prefix(500).map(LottieLayer.init)
        places = Dictionary(self.layers.enumerated().compactMap { index, layer in layer.id.map { ($0, index) } }, uniquingKeysWith: { first, _ in first })
    }

    /// Where a layer is, moved by its parents. A chain that never ends is cut off.
    func matrix(of index: Int, at frame: Double) -> CGAffineTransform {
        var matrix = layers[index].transform.matrix(at: frame, follows: layers[index].followsWay)
        var next = layers[index].parent.flatMap { places[$0] }
        var steps = 0
        while let current = next, steps < 64 {
            matrix = matrix.concatenating(layers[current].transform.matrix(at: frame, follows: layers[current].followsWay))
            next = layers[current].parent.flatMap { places[$0] }
            steps += 1
        }
        return matrix
    }
}

private struct LottieLayer: Sendable {
    enum Content: Sendable { case shapes([LottieItem]), nested(String), none }
    enum Matte: Sendable { case inside, outside }

    let id: Int?
    let parent: Int?
    let content: Content
    let transform: LottieTransform
    let masks: [LottieMask]
    let matte: Matte?
    /// It is only there to lend its shape to the layer below.
    let isMatte: Bool
    let multiplies: Bool
    let followsWay: Bool
    let start: Double
    let stretch: Double
    let size: CGSize
    private let isHidden: Bool
    private let shown: Range<Double>

    init(_ json: [String: Any]) {
        id = lottieNumber(json["ind"]).flatMap { Int(exactly: $0) }
        parent = lottieNumber(json["parent"]).flatMap { Int(exactly: $0) }
        transform = LottieTransform(json["ks"] as? [String: Any] ?? [:])
        masks = (json["masksProperties"] as? [[String: Any]] ?? []).prefix(32).compactMap(LottieMask.init)
        matte = switch lottieNumber(json["tt"]) { case 1: .inside; case 2: .outside; default: nil }
        isMatte = lottieNumber(json["td"]) == 1
        multiplies = lottieNumber(json["bm"]) == 1
        followsWay = lottieNumber(json["ao"]) == 1
        isHidden = json["hd"] as? Bool == true
        start = lottieNumber(json["st"]) ?? 0
        let stretch = lottieNumber(json["sr"]) ?? 1
        self.stretch = stretch > 0 ? stretch : 1
        size = CGSize(width: lottieNumber(json["w"]) ?? 0, height: lottieNumber(json["h"]) ?? 0)
        let first = lottieNumber(json["ip"]) ?? 0
        shown = first..<max(first, lottieNumber(json["op"]) ?? .greatestFiniteMagnitude)
        content = switch lottieNumber(json["ty"]) {
        case 0: (json["refId"] as? String).map(Content.nested) ?? .none
        case 4: .shapes(LottieItem.list(json["shapes"], depth: 0))
        default: .none
        }
    }

    func isShown(at frame: Double) -> Bool { !isHidden && shown.contains(frame) }
}

private struct LottieMask: Sendable {
    private let path: LottiePathTrack
    private let cuts: Bool

    init?(_ json: [String: Any]) {
        guard let mode = json["mode"] as? String, mode == "a" || mode == "s", let path = LottiePathTrack(json["pt"]) else { return nil }
        self.path = path
        cuts = (mode == "s") != (json["inv"] as? Bool == true)
    }

    func clip(_ context: CGContext, at frame: Double) {
        let shape = CGMutablePath()
        path.value(at: frame).add(to: shape, .identity)
        if cuts {
            shape.addRect(CGRect(x: -1e5, y: -1e5, width: 2e5, height: 2e5))
            context.addPath(shape)
            context.clip(using: .evenOdd)
        } else {
            context.addPath(shape)
            context.clip()
        }
    }
}

// MARK: - Values over time

/// How a value gets from one key to the next: a curve through (0, 0) and (1, 1).
private struct LottieEase: Sendable {
    let x1: Double, y1: Double, x2: Double, y2: Double

    func callAsFunction(_ x: Double) -> Double {
        if x1 == y1 && x2 == y2 { return x }
        func at(_ t: Double, _ a: Double, _ b: Double) -> Double {
            let u = 1 - t
            return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t
        }
        var low = 0.0, high = 1.0, t = x
        for _ in 0..<24 {
            let found = at(t, x1, x2)
            if abs(found - x) < 1e-5 { break }
            if found < x { low = t } else { high = t }
            t = (low + high) / 2
        }
        return at(t, y1, y2)
    }

    /// One for each number of the value, or a single one for all.
    static func list(_ key: [String: Any]) -> [LottieEase] {
        guard let from = key["o"] as? [String: Any], let to = key["i"] as? [String: Any],
              let x1 = lottieNumbers(from["x"]), let y1 = lottieNumbers(from["y"]), let x2 = lottieNumbers(to["x"]), let y2 = lottieNumbers(to["y"]),
              !x1.isEmpty, x1.count == y1.count, x1.count == x2.count, x1.count == y2.count else { return [] }
        return x1.indices.map { LottieEase(x1: min(1, max(0, x1[$0])), y1: y1[$0], x2: min(1, max(0, x2[$0])), y2: y2[$0]) }
    }
}

/// The keys around a frame, and how far it is between them.
private struct LottieKeys<Value: Sendable>: Sendable {
    struct Key: Sendable {
        var time: Double
        var start: Value
        var end: Value
        var eases: [LottieEase]
        var holds: Bool
        /// The bend of the way between two positions.
        var bend: (out: [Double], in: [Double])?
    }
    let keys: [Key]

    init?(_ json: [[String: Any]], _ read: (Any?) -> Value?) {
        var starts: [Value] = []
        for (index, key) in json.enumerated() {
            // Older files name the end of a key instead of the start of the next one.
            guard let start = read(key["s"]) ?? (index > 0 ? read(json[index - 1]["e"]) : nil) else { return nil }
            starts.append(start)
        }
        var keys: [Key] = []
        for (index, key) in json.enumerated() {
            guard let time = lottieNumber(key["t"]) else { return nil }
            var bend: (out: [Double], in: [Double])?
            if let out = lottieNumbers(key["to"]), let into = lottieNumbers(key["ti"]), out.count > 1, into.count > 1, (out + into).contains(where: { $0 != 0 }) {
                bend = (out, into)
            }
            keys.append(Key(time: time, start: starts[index], end: read(key["e"]) ?? (index + 1 < starts.count ? starts[index + 1] : starts[index]),
                            eases: LottieEase.list(key), holds: lottieNumber(key["h"]) == 1, bend: bend))
        }
        guard !keys.isEmpty else { return nil }
        self.keys = keys
    }

    /// The key a frame belongs to and its share of the way to the next, before easing. Nil past the last.
    func find(_ frame: Double) -> (key: Key, progress: Double)? {
        guard let index = keys.lastIndex(where: { $0.time <= frame }) else { return (keys[0], 0) }
        guard index + 1 < keys.count, keys[index + 1].time > keys[index].time else { return nil }
        let key = keys[index]
        return (key, key.holds ? 0 : (frame - key.time) / (keys[index + 1].time - key.time))
    }

    var last: Value { keys[keys.count - 1].start }
}

/// One or more numbers, such as an angle, a place or a colour.
private struct LottieTrack: Sendable {
    private let still: [Double]
    private let keys: LottieKeys<[Double]>?

    init(_ json: Any?, _ fallback: [Double]) {
        let json = json as? [String: Any]
        if let list = json?["k"] as? [[String: Any]] {
            // Every key has as many numbers as are asked for later.
            keys = LottieKeys(list) { lottieNumbers($0).flatMap { $0.count >= fallback.count ? $0 : nil } }
            still = keys?.last ?? fallback
        } else {
            keys = nil
            let numbers = lottieNumbers(json?["k"]) ?? fallback
            still = numbers.count >= fallback.count ? numbers : fallback
        }
    }

    func value(at frame: Double) -> [Double] {
        guard let keys else { return still }
        guard let (key, progress) = keys.find(frame) else { return keys.last }
        guard progress > 0, key.start.count == key.end.count else { return key.start }
        if let bend = key.bend, key.start.count > 1 {
            return Self.along(key.start, key.end, bend, key.eases.first?(progress) ?? progress)
        }
        return key.start.indices.map { index in
            let eased = key.eases.isEmpty ? progress : key.eases[min(index, key.eases.count - 1)](progress)
            return key.start[index] + (key.end[index] - key.start[index]) * eased
        }
    }

    func number(at frame: Double) -> Double { value(at: frame).first ?? 0 }
    func point(at frame: Double) -> CGPoint {
        let value = value(at: frame)
        return CGPoint(x: value.first ?? 0, y: value.count > 1 ? value[1] : 0)
    }

    /// The direction of a bent way at a frame.
    func heading(at frame: Double) -> Double? {
        guard let keys, let (key, _) = keys.find(frame) ?? keys.keys.dropLast().last.map({ ($0, 1) }), key.bend != nil else { return nil }
        let from = point(at: frame - 0.05), to = point(at: frame + 0.05)
        return from == to ? nil : atan2(to.y - from.y, to.x - from.x)
    }

    /// A place on a bent way, at a share of its length.
    private static func along(_ start: [Double], _ end: [Double], _ bend: (out: [Double], in: [Double]), _ progress: Double) -> [Double] {
        let from = CGPoint(x: start[0], y: start[1]), to = CGPoint(x: end[0], y: end[1])
        let out = CGPoint(x: from.x + bend.out[0], y: from.y + bend.out[1]), into = CGPoint(x: to.x + bend.in[0], y: to.y + bend.in[1])
        let curve = LottieCurve(from, out, into, to)
        // Some movements go past their end and come back.
        guard (0...1).contains(progress) else { return [from.x + (to.x - from.x) * progress, from.y + (to.y - from.y) * progress] }
        let point = curve.point(curve.position(at: progress))
        return [point.x, point.y]
    }
}

private struct LottieTransform: Sendable {
    private let anchor: LottieTrack, position: LottieTrack, scale: LottieTrack, rotation: LottieTrack, fade: LottieTrack

    init(_ json: [String: Any]) {
        anchor = LottieTrack(json["a"], [0, 0])
        position = LottieTrack(json["p"], [0, 0])
        scale = LottieTrack(json["s"], [100, 100])
        rotation = LottieTrack(json["r"], [0])
        fade = LottieTrack(json["o"], [100])
    }

    /// `follows` turns it to where its way leads. A repeated step is taken more than once.
    func matrix(at frame: Double, follows: Bool = false, times: Double = 1) -> CGAffineTransform {
        let anchor = anchor.point(at: frame), way = position.point(at: frame), scale = scale.point(at: frame)
        var angle = rotation.number(at: frame) * .pi / 180 * times
        if follows, let heading = position.heading(at: frame) { angle += heading }
        return CGAffineTransform(translationX: way.x * times + (times == 1 ? 0 : anchor.x * (1 - times)), y: way.y * times + (times == 1 ? 0 : anchor.y * (1 - times)))
            .rotated(by: angle)
            .scaledBy(x: pow(scale.x / 100, times), y: pow(scale.y / 100, times))
            .translatedBy(x: -anchor.x, y: -anchor.y)
    }

    func opacity(at frame: Double) -> Double { min(1, max(0, fade.number(at: frame) / 100)) }
}

// MARK: - Paths

private struct LottieCurve: Sendable {
    var a: CGPoint, b: CGPoint, c: CGPoint, d: CGPoint
    init(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) { self.a = a; self.b = b; self.c = c; self.d = d }

    private static let samples = 24

    func point(_ t: Double) -> CGPoint {
        let u = 1 - t
        let p: Double = u * u * u, q: Double = 3 * u * u * t, r: Double = 3 * u * t * t, s: Double = t * t * t
        let x: Double = p * a.x + q * b.x + r * c.x + s * d.x
        let y: Double = p * a.y + q * b.y + r * c.y + s * d.y
        return CGPoint(x: x, y: y)
    }

    /// The length up to each sample.
    private var lengths: [Double] {
        var result = [0.0], last = a
        for index in 1...Self.samples {
            let next = point(Double(index) / Double(Self.samples))
            result.append(result[index - 1] + hypot(next.x - last.x, next.y - last.y))
            last = next
        }
        return result
    }
    var length: Double { lengths[Self.samples] }

    /// Where on the curve a share of its length has been covered.
    func position(at share: Double) -> Double {
        let lengths = lengths, wanted = share * lengths[Self.samples]
        guard wanted > 0, let index = lengths.firstIndex(where: { $0 >= wanted }), index > 0 else { return share <= 0 ? 0 : 1 }
        let part = lengths[index] - lengths[index - 1]
        return (Double(index - 1) + (part > 0 ? (wanted - lengths[index - 1]) / part : 0)) / Double(Self.samples)
    }

    func cut(_ from: Double, _ to: Double) -> LottieCurve {
        func mix(_ p: CGPoint, _ q: CGPoint, _ t: Double) -> CGPoint { CGPoint(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t) }
        /// The point of the curve for three positions, one for each step of the construction.
        func blossom(_ r: Double, _ s: Double, _ t: Double) -> CGPoint {
            let ab = mix(a, b, r), bc = mix(b, c, r), cd = mix(c, d, r)
            return mix(mix(ab, bc, s), mix(bc, cd, s), t)
        }
        return LottieCurve(blossom(from, from, from), blossom(from, from, to), blossom(from, to, to), blossom(to, to, to))
    }
}

/// A line made of curves. More than one piece only after it was trimmed.
private struct LottiePath: Sendable {
    var pieces: [(curves: [LottieCurve], isClosed: Bool)] = []

    func add(to path: CGMutablePath, _ matrix: CGAffineTransform) {
        for piece in pieces {
            guard let first = piece.curves.first else { continue }
            path.move(to: first.a, transform: matrix)
            for curve in piece.curves {
                if curve.a == curve.b && curve.c == curve.d { path.addLine(to: curve.d, transform: matrix) }
                else { path.addCurve(to: curve.d, control1: curve.b, control2: curve.c, transform: matrix) }
            }
            if piece.isClosed { path.closeSubpath() }
        }
    }

    /// The part between two shares of the length. It may go past the end, and then goes on from the start.
    func trimmed(_ from: Double, _ to: Double) -> LottiePath {
        guard to - from < 1 - 1e-6 else { return self }
        guard to - from > 1e-6 else { return LottiePath() }
        let start = from - from.rounded(.down), end = start + to - from
        var result = LottiePath()
        for piece in pieces {
            let lengths = piece.curves.map(\.length), total = lengths.reduce(0, +)
            guard total > 0 else { continue }
            var parts: [[LottieCurve]] = []
            for (low, high) in end > 1 ? [(start, 1), (0, end - 1)] : [(start, end)] {
                var curves: [LottieCurve] = [], covered = 0.0
                for (curve, length) in zip(piece.curves, lengths) {
                    defer { covered += length }
                    let first = max(0, low * total - covered), last = min(length, high * total - covered)
                    guard length > 0, last - first > 1e-9 else { continue }
                    curves.append(first <= 0 && last >= length ? curve : curve.cut(curve.position(at: first / length), curve.position(at: last / length)))
                }
                if !curves.isEmpty { parts.append(curves) }
            }
            // Across the start of a closed line it is one piece.
            if parts.count == 2, piece.isClosed { parts = [parts[0] + parts[1]] }
            result.pieces += parts.map { ($0, false) }
        }
        return result
    }

    /// The points of a path with the handles beside them.
    struct Points: Sendable { var points: [CGPoint], ins: [CGPoint], outs: [CGPoint], isClosed: Bool }

    init() {}
    init(_ value: Points) {
        func at(_ index: Int, _ handle: CGPoint = .zero) -> CGPoint {
            CGPoint(x: value.points[index].x + handle.x, y: value.points[index].y + handle.y)
        }
        let count = value.points.count
        guard count > 0 else { return }
        let curves = (0..<(value.isClosed ? count : count - 1)).map { index in
            let next = (index + 1) % count
            return LottieCurve(at(index), at(index, value.outs[index]), at(next, value.ins[next]), at(next))
        }
        if !curves.isEmpty { pieces = [(curves, value.isClosed)] }
    }

    /// Clockwise from the top.
    static func ellipse(_ center: CGPoint, _ size: CGPoint) -> LottiePath {
        let w = size.x / 2, h = size.y / 2, x = w * 0.5522847498, y = h * 0.5522847498
        return closed(center, [(0, -h), (w, 0), (0, h), (-w, 0)], ins: [(-x, 0), (0, -y), (x, 0), (0, y)], outs: [(x, 0), (0, y), (-x, 0), (0, -y)])
    }

    /// Clockwise from the top of the right side.
    static func rectangle(_ center: CGPoint, _ size: CGPoint, _ radius: Double) -> LottiePath {
        let w = abs(size.x) / 2, h = abs(size.y) / 2, r = max(0, min(radius, w, h)), k = r * 0.5522847498
        // Where the corners' curves meet the sides. Without a radius the two of a corner are the same point.
        return closed(center, [(w, r - h), (w, h - r), (w - r, h), (r - w, h), (-w, h - r), (-w, r - h), (r - w, -h), (w - r, -h)],
                      ins: [(0, -k), (0, 0), (k, 0), (0, 0), (0, k), (0, 0), (-k, 0), (0, 0)],
                      outs: [(0, 0), (0, k), (0, 0), (-k, 0), (0, 0), (0, -k), (0, 0), (k, 0)])
    }

    private typealias Pair = (Double, Double)
    private static func closed(_ center: CGPoint, _ points: [Pair], ins: [Pair], outs: [Pair]) -> LottiePath {
        LottiePath(Points(points: points.map { CGPoint(x: $0.0 + center.x, y: $0.1 + center.y) }, ins: ins.map { CGPoint(x: $0.0, y: $0.1) },
                          outs: outs.map { CGPoint(x: $0.0, y: $0.1) }, isClosed: true))
    }
}

private struct LottiePathTrack: Sendable {
    private let still: LottiePath?
    private let keys: LottieKeys<LottiePath.Points>?

    init?(_ json: Any?) {
        guard let json = json as? [String: Any] else { return nil }
        if let points = Self.points(json["k"]) {
            still = LottiePath(points)
            keys = nil
        } else if let list = json["k"] as? [[String: Any]], let found = LottieKeys(list, Self.points) {
            still = nil
            keys = found
        } else { return nil }
    }

    /// In a key the points are the only entry of a list.
    private static func points(_ json: Any?) -> LottiePath.Points? {
        guard let json = json as? [String: Any] ?? (json as? [[String: Any]])?.first,
              let points = json["v"] as? [[Any]], let ins = json["i"] as? [[Any]], let outs = json["o"] as? [[Any]],
              points.count <= 5000, ins.count == points.count, outs.count == points.count else { return nil }
        func read(_ list: [[Any]]) -> [CGPoint]? {
            var points: [CGPoint] = []
            points.reserveCapacity(list.count)
            for pair in list {
                guard pair.count >= 2, let x = lottieNumber(pair[0]), let y = lottieNumber(pair[1]) else { return nil }
                points.append(CGPoint(x: x, y: y))
            }
            return points
        }
        guard let points = read(points), let ins = read(ins), let outs = read(outs) else { return nil }
        return LottiePath.Points(points: points, ins: ins, outs: outs, isClosed: json["c"] as? Bool ?? false)
    }

    func value(at frame: Double) -> LottiePath {
        if let still { return still }
        guard let keys else { return LottiePath() }
        guard let (key, progress) = keys.find(frame) else { return LottiePath(keys.last) }
        guard progress > 0, key.start.points.count == key.end.points.count else { return LottiePath(key.start) }
        let eased = key.eases.first?(progress) ?? progress
        func mix(_ from: [CGPoint], _ to: [CGPoint]) -> [CGPoint] {
            zip(from, to).map { CGPoint(x: $0.x + ($1.x - $0.x) * eased, y: $0.y + ($1.y - $0.y) * eased) }
        }
        return LottiePath(LottiePath.Points(points: mix(key.start.points, key.end.points), ins: mix(key.start.ins, key.end.ins),
                                            outs: mix(key.start.outs, key.end.outs), isClosed: key.start.isClosed))
    }
}

// MARK: - Shapes

private indirect enum LottieItem: Sendable {
    case group([LottieItem], LottieTransform)
    case path(LottiePathTrack)
    case ellipse(center: LottieTrack, size: LottieTrack)
    case rectangle(center: LottieTrack, size: LottieTrack, radius: LottieTrack)
    case trim(start: LottieTrack, end: LottieTrack, offset: LottieTrack)
    case merge(Merge)
    case copies(count: LottieTrack, offset: LottieTrack, LottieTransform, first: LottieTrack, last: LottieTrack)
    case paint(LottiePaint)

    enum Merge: Sendable { case join, subtract, intersect, exclude }

    static func list(_ json: Any?, depth: Int) -> [LottieItem] {
        guard depth < 16, let json = json as? [[String: Any]] else { return [] }
        return json.prefix(1000).compactMap { item in
            guard item["hd"] as? Bool != true else { return nil }
            switch item["ty"] as? String {
            case "gr":
                let items = item["it"] as? [[String: Any]] ?? []
                return .group(list(items, depth: depth + 1), LottieTransform(items.last { $0["ty"] as? String == "tr" } ?? [:]))
            case "sh": return LottiePathTrack(item["ks"]).map(LottieItem.path)
            case "el": return .ellipse(center: LottieTrack(item["p"], [0, 0]), size: LottieTrack(item["s"], [0, 0]))
            case "rc": return .rectangle(center: LottieTrack(item["p"], [0, 0]), size: LottieTrack(item["s"], [0, 0]), radius: LottieTrack(item["r"], [0]))
            case "tm": return .trim(start: LottieTrack(item["s"], [0]), end: LottieTrack(item["e"], [100]), offset: LottieTrack(item["o"], [0]))
            case "mm":
                switch lottieNumber(item["mm"]) {
                case 3: return .merge(.subtract)
                case 4: return .merge(.intersect)
                case 5: return .merge(.exclude)
                default: return .merge(.join)
                }
            case "rp":
                let step = item["tr"] as? [String: Any] ?? [:]
                return .copies(count: LottieTrack(item["c"], [1]), offset: LottieTrack(item["o"], [0]), LottieTransform(step),
                               first: LottieTrack(step["so"], [100]), last: LottieTrack(step["eo"], [100]))
            case "fl", "st", "gf", "gs": return LottiePaint(item).map(LottieItem.paint)
            default: return nil
            }
        }
    }
}

private struct LottiePaint: Sendable {
    struct Line: Sendable {
        let width: LottieTrack
        let cap: CGLineCap
        let join: CGLineJoin
        let miterLimit: Double
        let dashes: [LottieTrack]
        let dashOffset: LottieTrack?
    }
    struct Gradient: Sendable {
        let isRadial: Bool
        let count: Int
        let stops: LottieTrack
        let start: LottieTrack
        let end: LottieTrack
    }
    let color: LottieTrack
    let opacity: LottieTrack
    let evenOdd: Bool
    let gradient: Gradient?
    /// Nil for a filled shape.
    let line: Line?

    init?(_ json: [String: Any]) {
        let type = json["ty"] as? String
        color = LottieTrack(json["c"], [0, 0, 0])
        opacity = LottieTrack(json["o"], [100])
        evenOdd = lottieNumber(json["r"]) == 2
        if type == "gf" || type == "gs" {
            guard let stops = json["g"] as? [String: Any], let count = lottieNumber(stops["p"]), (1...64).contains(count) else { return nil }
            gradient = Gradient(isRadial: lottieNumber(json["t"]) == 2, count: Int(count), stops: LottieTrack(stops["k"], []),
                                start: LottieTrack(json["s"], [0, 0]), end: LottieTrack(json["e"], [0, 0]))
        } else { gradient = nil }
        if type == "st" || type == "gs" {
            let dashes = (json["d"] as? [[String: Any]] ?? []).prefix(16)
            let cap: CGLineCap = switch lottieNumber(json["lc"]) { case 2: .round; case 3: .square; default: .butt }
            let join: CGLineJoin = switch lottieNumber(json["lj"]) { case 2: .round; case 3: .bevel; default: .miter }
            line = Line(width: LottieTrack(json["w"], [0]), cap: cap, join: join, miterLimit: lottieNumber(json["ml"]) ?? 4,
                        dashes: dashes.filter { $0["n"] as? String != "o" }.map { LottieTrack($0["v"], [0]) },
                        dashOffset: dashes.first { $0["n"] as? String == "o" }.map { LottieTrack($0["v"], [0]) })
        } else { line = nil }
    }
}

/// A shape as it is at one moment, ready to be drawn.
private struct LottiePaintedShape {
    var path: CGPath
    var matrix: CGAffineTransform
    var paint: LottiePaint
    var opacity: Double
    var frame: Double

    func draw(in context: CGContext) {
        let opacity = opacity * min(1, max(0, paint.opacity.number(at: frame) / 100))
        let width = paint.line?.width.number(at: frame) ?? 1
        guard opacity > 0, width > 0, !path.isEmpty else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.concatenate(matrix)
        // Every way on from here uses the path up. One that is left over would become part of the next shape.
        context.addPath(path)
        if let line = paint.line {
            context.setLineWidth(width)
            context.setLineCap(line.cap)
            context.setLineJoin(line.join)
            context.setMiterLimit(line.miterLimit)
            let dashes = line.dashes.map { CGFloat(max(0, $0.number(at: frame))) }
            if dashes.contains(where: { $0 > 0.01 }) { context.setLineDash(phase: line.dashOffset?.number(at: frame) ?? 0, lengths: dashes) }
        }
        if let gradient = paint.gradient {
            if paint.line != nil { context.replacePathWithStrokedPath() }
            context.clip(using: paint.evenOdd ? .evenOdd : .winding)
            gradient.draw(in: context, at: frame, opacity: opacity)
            return
        }
        let color = paint.color.value(at: frame).map { min(1, max(0, $0)) }
        if paint.line != nil {
            context.setStrokeColor(red: color[0], green: color[1], blue: color[2], alpha: opacity)
            context.strokePath()
        } else {
            context.setFillColor(red: color[0], green: color[1], blue: color[2], alpha: opacity)
            context.fillPath(using: paint.evenOdd ? .evenOdd : .winding)
        }
    }
}

extension LottiePaint.Gradient {
    fileprivate func draw(in context: CGContext, at frame: Double, opacity: Double) {
        // First a place and a colour for each stop, then, when it has any, places with their opacity.
        let values = stops.value(at: frame), colors = count * 4
        guard values.count >= colors, values.count % 2 == 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return }
        typealias Stop = (place: Double, values: [Double])
        let alphas: [Stop] = stride(from: colors, to: values.count - 1, by: 2).map { (values[$0], [values[$0 + 1]]) }
        let solid: [Stop] = (0..<count).map { (values[$0 * 4], Array(values[($0 * 4 + 1)...($0 * 4 + 3)])) }
        func mix(_ stops: [Stop], at place: Double) -> [Double] {
            guard let next = stops.firstIndex(where: { $0.place >= place }) else { return stops[stops.count - 1].values }
            guard next > 0, stops[next].place > stops[next - 1].place else { return stops[next].values }
            let before = stops[next - 1], after = stops[next]
            let share = (place - before.place) / (after.place - before.place)
            return zip(before.values, after.values).map { $0 + ($1 - $0) * share }
        }
        let places = Set((solid + alphas).map { $0.place }).sorted()
        var components: [CGFloat] = []
        for place in places {
            let alpha = alphas.isEmpty ? 1 : mix(alphas, at: place)[0]
            for value in mix(solid, at: place) + [alpha * opacity] { components.append(min(1, max(0, value))) }
        }
        guard let gradient = CGGradient(colorSpace: space, colorComponents: components, locations: places.map { CGFloat($0) }, count: places.count) else { return }
        let from = start.point(at: frame), to = end.point(at: frame), both: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        if isRadial {
            context.drawRadialGradient(gradient, startCenter: from, startRadius: 0, endCenter: from, endRadius: hypot(to.x - from.x, to.y - from.y), options: both)
        } else {
            context.drawLinearGradient(gradient, start: from, end: to, options: both)
        }
    }
}

private enum LottieShapes {
    /// A line that a later item of the list can still shorten.
    private final class Line {
        var path: LottiePath
        /// Instead of the path, once several were merged into one.
        let merged: CGPath?
        init(_ path: LottiePath, merged: CGPath? = nil) { self.path = path; self.merged = merged }

        func add(to outline: CGMutablePath, _ matrix: CGAffineTransform) {
            if let merged { outline.addPath(merged, transform: matrix) } else { path.add(to: outline, matrix) }
        }
    }
    private struct Placed { var line: Line; var matrix: CGAffineTransform }
    private struct Paint { var paint: LottiePaint; var lines: [Placed]; var matrix: CGAffineTransform; var opacity: Double }

    private static let maxPaints = 5000

    /// What a layer shows, the topmost first.
    static func resolve(_ items: [LottieItem], at frame: Double) -> [LottiePaintedShape] {
        var paints: [Paint] = []
        _ = collect(items, .identity, 1, frame, &paints)
        return paints.map { paint in
            let path = CGMutablePath()
            for placed in paint.lines { placed.line.add(to: path, placed.matrix) }
            return LottiePaintedShape(path: path, matrix: paint.matrix, paint: paint.paint, opacity: paint.opacity, frame: frame)
        }
    }

    /// The lines of a list, each where it is in it. A paint takes the lines before it, and those
    /// of the groups before it. A trim shortens them, for the paints before it too.
    private static func collect(_ items: [LottieItem], _ matrix: CGAffineTransform, _ opacity: Double, _ frame: Double,
                                _ paints: inout [Paint]) -> [Placed] {
        var lines: [Placed] = []
        let before = paints.count
        func add(_ path: LottiePath) { lines.append(Placed(line: Line(path), matrix: .identity)) }
        for item in items {
            switch item {
            case .group(let inner, let transform):
                let own = transform.matrix(at: frame)
                lines += collect(inner, own.concatenating(matrix), opacity * transform.opacity(at: frame), frame, &paints)
                    .map { Placed(line: $0.line, matrix: $0.matrix.concatenating(own)) }
            case .path(let track): add(track.value(at: frame))
            case .ellipse(let center, let size): add(.ellipse(center.point(at: frame), size.point(at: frame)))
            case .rectangle(let center, let size, let radius):
                add(.rectangle(center.point(at: frame), size.point(at: frame), radius.number(at: frame)))
            case .trim(let start, let end, let offset):
                let one = start.number(at: frame) / 100, other = end.number(at: frame) / 100, turn = offset.number(at: frame) / 360
                let from = min(1, max(0, min(one, other))), to = min(1, max(0, max(one, other)))
                for placed in lines { placed.line.path = placed.line.path.trimmed(from + turn, to + turn) }
            case .merge(let how):
                // A group without a line in it takes no part.
                let outlines = lines.map(outline).filter { !$0.isEmpty }
                guard var merged = outlines.first else { continue }
                for next in outlines.dropFirst() {
                    merged = switch how {
                    case .join: joined(merged, next)
                    case .subtract: merged.subtracting(next)
                    case .intersect: merged.intersection(next)
                    case .exclude: merged.symmetricDifference(next)
                    }
                }
                lines = [Placed(line: Line(LottiePath(), merged: merged), matrix: .identity)]
            case .copies(let count, let offset, let step, let first, let last):
                let own = Array(paints[before...]), back = matrix.inverted(), offset = offset.number(at: frame)
                // Copies of copies add up.
                let count = min(Int(min(100, max(0, count.number(at: frame).rounded()))), maxPaints / max(1, own.count))
                paints.removeSubrange(before...)
                for index in 0..<count {
                    let move = step.matrix(at: frame, times: Double(index) + offset), share = count > 1 ? Double(index) / Double(count - 1) : 0
                    let fade = (first.number(at: frame) * (1 - share) + last.number(at: frame) * share) / 100
                    paints += own.map {
                        Paint(paint: $0.paint, lines: $0.lines, matrix: $0.matrix.concatenating(back).concatenating(move).concatenating(matrix),
                              opacity: $0.opacity * fade)
                    }
                }
            case .paint(let paint): paints.append(Paint(paint: paint, lines: lines, matrix: matrix, opacity: opacity))
            }
        }
        return lines
    }

    private static func joined(_ one: CGPath, _ other: CGPath) -> CGPath {
        let path = CGMutablePath()
        path.addPath(one)
        path.addPath(other)
        return path
    }

    private static func outline(_ placed: Placed) -> CGPath {
        let path = CGMutablePath()
        placed.line.add(to: path, placed.matrix)
        return path
    }
}
