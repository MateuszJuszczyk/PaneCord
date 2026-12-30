import CoreGraphics
import Foundation
import Testing
@testable import PaneCordKit

@Suite struct LottieAnimationTests {
    private static func square(_ color: String, _ x: Int = 50, size: Int = 40) -> String {
        #"{"ty":"gr","it":[{"ty":"rc","p":{"k":[\#(x),50]},"s":{"k":[\#(size),\#(size)]},"r":{"k":0}},{"ty":"fl","c":{"k":[\#(color),1]},"o":{"k":100},"r":1},{"ty":"tr","p":{"k":[0,0]},"a":{"k":[0,0]},"s":{"k":[100,100]},"r":{"k":0},"o":{"k":100}}]}"#
    }
    private static func layer(_ shapes: String, _ more: String = "", move: String = #""p":{"k":[0,0]}"#) -> String {
        #"{"ty":4,"ip":0,"op":60,"st":0,"ks":{\#(move)},"shapes":[\#(shapes)]\#(more)}"#
    }
    private static func data(_ layers: [String], assets: String = "") -> Data { Data(file(layers, assets: assets).utf8) }
    private static func file(_ layers: [String], assets: String = "") -> String {
        #"{"v":"5.7","fr":60,"ip":0,"op":60,"w":100,"h":100,"assets":[\#(assets)],"layers":[\#(layers.joined(separator: ","))]}"#
    }

    /// The colour at a place, counted from the top left.
    private func color(_ image: CGImage, _ x: Int, _ y: Int) throws -> [Int] {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                             space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<4).map { Int(bytes[(y * image.width + x) * 4 + $0]) }
    }
    private func picture(_ layers: [String], assets: String = "", at index: Int = 0) throws -> CGImage {
        let animation = try #require(LottieAnimation(Self.data(layers, assets: assets)))
        return try #require(animation.image(at: index, pixels: 100))
    }
    private let red = [255, 0, 0, 255], blue = [0, 0, 255, 255], empty = [0, 0, 0, 0]

    @Test func aLayerMovesBetweenItsKeysAndIsDrawnThirtyTimesASecond() throws {
        let move = #""p":{"a":1,"k":[{"t":0,"s":[0,0],"i":{"x":1,"y":1},"o":{"x":0,"y":0}},{"t":60,"s":[60,0]}]}"#
        let animation = try #require(LottieAnimation(Self.data([Self.layer(Self.square("1,0,0", 20, size: 20), move: move)])))
        #expect(animation.count == 30 && abs(animation.delay - 1.0 / 30) < 1e-9)
        let first = try #require(animation.image(at: 0, pixels: 100)), middle = try #require(animation.image(at: 15, pixels: 200))
        #expect(try color(first, 20, 50) == red && color(first, 50, 50) == empty)
        #expect(middle.width == 200)
        #expect(try color(middle, 100, 100) == red && color(middle, 40, 100) == empty)
    }

    @Test func theFirstLayerIsOnTopAndTheFirstShapeToo() throws {
        let image = try picture([Self.layer(Self.square("1,0,0", 50, size: 20)), Self.layer(Self.square("0,0,1", 50) + "," + Self.square("0,1,0", 50, size: 60))])
        #expect(try color(image, 50, 50) == red)
        #expect(try color(image, 65, 50) == blue)
        #expect(try color(image, 75, 50) == [0, 255, 0, 255])
    }

    @Test(arguments: [(1, true), (2, false)]) func aMatteCutsTheLayerBelowIt(mode: Int, keepsInside: Bool) throws {
        let image = try picture([Self.layer(Self.square("1,1,1", 50, size: 20), #","td":1"#), Self.layer(Self.square("1,0,0", 50), #","tt":\#(mode)"#)])
        #expect(try color(image, 50, 50) == (keepsInside ? red : empty))
        #expect(try color(image, 65, 50) == (keepsInside ? empty : red))
    }

    /// A line without a width left its outline behind, and the next shape was drawn in it.
    @Test func aLineWithoutAWidthLeavesNothingBehind() throws {
        let thin = #"{"ty":"gr","it":[{"ty":"rc","p":{"k":[50,50]},"s":{"k":[80,80]},"r":{"k":0}},{"ty":"st","c":{"k":[1,1,1,1]},"o":{"k":100},"w":{"k":0},"lc":1,"lj":1},{"ty":"tr"}]}"#
        let image = try picture([Self.layer(Self.square("1,0,0", 50, size: 20)), Self.layer(thin)])
        #expect(try color(image, 50, 50) == red)
        #expect(try color(image, 20, 50) == empty)
    }

    @Test func mergedPathsShowWhereTheyMeet() throws {
        func rect(_ x: Int) -> String { #"{"ty":"rc","p":{"k":[\#(x),50]},"s":{"k":[40,40]},"r":{"k":0}}"# }
        let both = #"{"ty":"gr","it":[\#(rect(40)),\#(rect(60)),{"ty":"mm","mm":4},{"ty":"fl","c":{"k":[1,0,0,1]},"o":{"k":100},"r":1},{"ty":"tr"}]}"#
        let image = try picture([Self.layer(both)])
        #expect(try color(image, 50, 50) == red)
        #expect(try color(image, 30, 50) == empty && color(image, 70, 50) == empty)
    }

    @Test func aTrimShortensTheLineBeforeIt() throws {
        let line = #"{"ty":"gr","it":[{"ty":"sh","ks":{"k":{"c":false,"v":[[10,50],[90,50]],"i":[[0,0],[0,0]],"o":[[0,0],[0,0]]}}},{"ty":"st","c":{"k":[1,0,0,1]},"o":{"k":100},"w":{"k":10},"lc":1,"lj":1},{"ty":"tm","s":{"k":25},"e":{"k":50},"o":{"k":0},"m":1},{"ty":"tr"}]}"#
        let image = try picture([Self.layer(line)])
        #expect(try color(image, 40, 50) == red)
        #expect(try color(image, 20, 50) == empty && color(image, 60, 50) == empty)
    }

    @Test func aNestedCompositionHasItsOwnTimeAndIsClipped() throws {
        let inner = Self.layer(Self.square("1,0,0", 50, size: 90)).replacingOccurrences(of: #""ip":0"#, with: #""ip":30"#)
        let outer = #"{"ty":0,"refId":"in","ip":0,"op":60,"st":-30,"w":60,"h":100,"ks":{}}"#
        let image = try picture([outer], assets: #"{"id":"in","layers":[\#(inner)]}"#)
        #expect(try color(image, 50, 50) == red && color(image, 70, 50) == empty)
    }

    @Test func filesThatNeverEndOrAreDamagedComeBack() throws {
        #expect(LottieAnimation(Data()) == nil && LottieAnimation(Data("{}".utf8)) == nil && LottieAnimation(Data([0x89, 0x50])) == nil)
        // A composition in itself, many times over, and a layer that is its own parent.
        let loop = #"{"ty":0,"refId":"a","ip":0,"op":60,"st":0,"w":100,"h":100,"ks":{},"ind":1,"parent":1}"#
        let endless = try #require(LottieAnimation(Self.data([loop], assets: #"{"id":"a","layers":[\#(Array(repeating: loop, count: 40).joined(separator: ","))]}"#)))
        let clock = ContinuousClock(), start = clock.now
        #expect(endless.image(at: 0, pixels: 32) != nil)
        #expect(clock.now - start < .seconds(5))
        let data = Self.data([Self.layer(Self.square("1,0,0"))])
        for end in stride(from: 1, to: data.count, by: 5) { #expect(LottieAnimation(data.prefix(end)) == nil) }
        for (from, to) in [("[50,50]", "[]"), ("[40,40]", #"["a"]"#), ("[1,0,0,1]", "[1]"), ("100", "-1e300")] {
            let odd = String(decoding: data, as: UTF8.self).replacingOccurrences(of: from, with: to)
            _ = LottieAnimation(Data(odd.utf8))?.image(at: 0, pixels: 32)
        }
    }

    /// Numbers no picture has, colours with too few parts, and copies of copies of copies.
    @Test(arguments: [
        #"{"fr":60,"ip":0,"op":1e300,"w":100,"h":100,"layers":[{"ty":4,"ind":1e300,"parent":-1e300,"ip":0,"op":1e300,"ks":{},"shapes":[]}]}"#,
        file([layer(#"{"ty":"gr","it":[{"ty":"rc","p":{"k":[50,50]},"s":{"k":[40,40]},"r":{"k":0}},{"ty":"fl","c":{"a":1,"k":[{"t":0,"s":[1]},{"t":9,"s":[0]}]},"o":{"k":100}},{"ty":"tr"}]}"#)]),
        file([layer(#"{"ty":"gr","it":[{"ty":"rc","p":{"a":1,"k":[{"t":0,"s":[1]}]},"s":{"k":[40,40]},"r":{"k":0}},{"ty":"fl","c":{"k":[1,0,0]},"o":{"k":100}},\#(Array(repeating: #"{"ty":"rp","c":{"k":1e300},"o":{"k":0},"tr":{"p":{"k":[1,0]}}}"#, count: 6).joined(separator: ",")),{"ty":"tr"}]}"#)]),
        file((0..<450).map { _ in layer(square("1,0,0"), #","tt":1"#) }),
    ]) func hostileFilesDoNoHarm(file: String) throws {
        let clock = ContinuousClock(), start = clock.now
        if let animation = LottieAnimation(Data(file.utf8)) {
            #expect(animation.count <= 1800)
            _ = animation.image(at: 0, pixels: 32)
        }
        #expect(clock.now - start < .seconds(10))
    }

    @Test func thePipelineDrawsAStickerFromItsFile() async throws {
        let data = Self.data([Self.layer(Self.square("1,0,0"))])
        let moving = try #require(MediaPipeline.decode(data, maxPixel: 128, animated: true))
        #expect(moving.pixelSize == CGSize(width: 128, height: 128))
        let stream = try #require(moving.stream)
        #expect(stream.delays.count == 30)
        #expect(await stream.frame(7)?.width == 128)
        #expect(MediaPipeline.decode(data, maxPixel: 128, animated: false)?.isAnimated == false)
    }
}
