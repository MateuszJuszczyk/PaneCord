import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import PaneCordKit

@Suite struct AnimatedWebPTests {
    /// Six frames of 24 by 24 points. One file has transparency and frames that empty their place,
    /// the other frames that are drawn over the ones before.
    private static let samples = ["""
UklGRnQEAABXRUJQVlA4WAoAAAASAAAAFwAAFwAAQU5JTQYAAAAAAAAAAABBTk1GrgAAAAEAAAIAAAoAABAAACgAAANBTFBIIwAAABEXIBBIAtt+yYgIDTVtG0GZby+ve0ke0kKI6H98YAJAngwBAF\
ZQOCBqAAAA8AMAnQEqCwARAD5tKpFFpCKhmAQAQAbEtgBOl0AagABEJBoa+0J8AAD+8Mu/chOBP1NZbG0wXc/D5G2PLonNzX/7iH/zRF+f/9CY6dwJVx/t2HkgmFf4J4do5MTFfihkmBQyAE6IGgAA\
AEFOTUaWAAAAAgAAAgAACAAAEAAAMgAAAkFMUEgfAAAAERcgEEji3G/niAgNg2wj9XTe5xwf9RAi+h9/RqDNEABWUDggVgAAAJAEAJ0BKgkAEQA+bSySRaQioZgEAEAGxKAJ0twCWAYIB+gHv/gRiQ\
J/n2CgAAD+y139pXHV+//KJNJd3+PkECJuf/fNL/DqC9Kj/kFyTQdx0IiFwAAAQU5NRpYAAAACAAACAAAJAAAQAAA8AAACQUxQSB8AAAARFyAWTPGwMygiQsNM2zbuO34lOaSFENH/8LeCNkMAAFZQ\
OCBWAAAAMAQAnQEqCgARAD5tKpJFpCKhmAQAQAbEoAnS6AfgBLAMEA/QD3/wMQwAAP4rwK/jPLqcm/iZG0Cn39Aibn/ybf+xlnY3+tD8kuSaG30/YlHo6vUpAABBTk1GpAAAAAIAAAIAAAwAABAAAE\
YAAAJBTFBIIAAAABEXIBBI0l1o9ogIBwORZCwdv488ktIgov9htp+ApO4AVlA4IGQAAABwAwCdASoNABEAPm0sk0WkIqGYBABABsS2AE6ZQiQBLAALLMwA/rgj/I1OpzBnr/wb/5leQTQDhX156/1f\
vF+E3xnp/yb/5aHxd8+/scmKe/qXDftfsEMmQChkadg1DeXVkAAAQU5NRqYAAAACAAACAAAPAAAQAABQAAACQUxQSB8AAAARFyAQSPJbd9iICAczbdu4IMtv95BuDCL6H8x+gTZ3AFZQOCBmAAAAkA\
QAnQEqEAARAD5tLJNFpCKhmAQAQAbEtgBbgKC/APwAPEAAz/l88Dy6KcYAAP7+bsRuHunk+9vx9f8DYNr6pmMBSsbTFE0bWXzvwE8O/o5MU9/UuG/a/YIZUF2U2LbyxLDEHIAAQU5NRvwAAAAAAAAA\
AAAXAAAXAABaAAACQUxQSCoAAAARFyAQSBLa32O6iAgHBY2kRoMd/OARpU+rIKL/4wAAAACdPy3hqvgG5jJWUDggsgAAABAHAJ0BKhgAGAA+bSiSRaQiIZgMBgBABsS1AFv4xugO4L6BJgP8B+AGOA\
/SD1/+iZ0nL/M+5T5NYSDAgPeeEEJAAP7/KnRP6StJ6/WEuDK5fZwzDl1VJh140qkuu+d/2BADF/JEr+dmObD76ZKwyfrG8FO/nqoSlccNZCIXZFjSzWziXi0GLIT4LldYre+fnQnSa4Ts7B6IeXcR\
T4fz6/xkP0/j8Kru3Df/oIB5GdoAAAA=
""", """
UklGRpIEAABXRUJQVlA4WAoAAAACAAAAFwAAFwAAQU5JTQYAAAAAAAAAAABBTk1GJAEAAAAAAAAAABcAABcAACgAAAJWUDggDAEAAJAIAJ0BKhgAGAA+USKNRKOiIRgMBAA4BQS0FmBfgCzIvQHmAO\
8A/mbjDOAbwENy+2beAP6rtoG6q8AB+oHo2frl8Jv66fsB7JwFgkzYAP7zAT8jXr/afI8NDsX/Nnn+A6LzNSLzb8LdBdkQPn//4l1UWshXCIgwMn+pWsAF/3T/EBSiJVcnNogV5G931d1mv//Z2fIZ\
eZIvOLhw2y5dDhG5cjS0G5mSEvuAn5bTCgVn/s1ODO/8es/8B/4NCf5Vm/+VOeC69RRXTh/+Z3+J0ZbN+DaxN/BtcWXr1qBi/d7GbHqEI/+7lEt+CuZXjaItY0+f+5wPE/nT2miv/ln0RQj2KN7gul\
VJrzQAAABBTk1GfgAAAAEAAAIAAAgAAAcAADIAAABWUDggZgAAAFQBAJ0BKgkACAAAABwlqAAEdAAA/vB1/5Nz/4xf/FB//84fZd/9/PZd/9/PZd/9/PZd6N//5ILPxOxf/1N8//5ILPxOxfVN//+1\
Ef81Q/5O/g3//9Xbf/2oj/mqH/J38G//qygAAEFOTUZqAAAAAgAAAgAACQAABwAAPAAAAFZQOCBSAAAAVAEAnQEqCgAIAAAAHCWoAAR0AAD+6vv/+0b3/3WH/uiSf4n/0ELP9iD//uQCX/+ghZ/sQf\
8J///y5P/mpEf6E///mXn/BX/mpEf6E//zEwAAAEFOTUaEAAAABAAAAgAACAAABwAARgAAAFZQOCBsAAAAVAEAnQEqCQAIAAAAHCWoAAWMAAD8e//eYz/96Z/7y7//99Tf2Adrv/45f2Adrv/45f2A\
drv/45f2Adrv/2//zymfzO2v/7+q+D/+eUz+Z21/uT//+aL/8U8vn7S//vtL/n3/xTy+ftL+rwAAQU5NRmQAAAAFAAACAAAJAAAHAABQAAAAVlA4IEwAAAC0AQCdASoKAAgAAAAcJagAA2EfehwAAP\
77bn6+B//J/9bMj/cOf/+U/N//rZkf7hz/5T9/+TP/CJX/gh//7Sz8Of+ESv/BD/lwAAAAQU5NRkoBAAAAAAAAAAAXAAAXAABaAAACVlA4IDIBAADQCQCdASoYABgAPkUaikQioaEb9AAoBES2FmBf\
gCzIvQHmAO8g/gH3ASxfiGBvAPxA/I7kUO3NoA/oH5AY4D9QPQA6aDzQOsA8lj2VfIzB9zysLcFKTIAA/vU278n/9H5/mfSnyjIEDsZiiLLGYon+hxqIFqRu/94yULOUnW9Seg1RipbEO5/lfIwfxf\
82/+NB/+EGiWTaNqY2Gu3jx9WE/s29pR/7/6n137oqj/+/+n8JNz98bLa47PNr6+aBi7N7zFO0trhO8qlXiNQ8qELGg8JrcYTmPRynE122MDi/T/dfv/cP/BoT/Ks3/ypzwXLz893/M7/E6Mtm/BtY\
m/g2uLL161AxfqEv+vfTSjmjrA4T/Uf3fGqnoyqT0dX+gAC0QzgYIs/9fl0VQvi6/uEAAAA=
"""]

    private static func data(_ index: Int) throws -> Data { try #require(Data(base64Encoded: samples[index])) }

    private func pixels(_ image: CGImage) throws -> [UInt8] {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                             space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return Array(UnsafeBufferPointer(start: bytes, count: image.width * image.height * 4))
    }

    @Test(arguments: [0, 1]) func everyFrameIsWhatTheSystemDraws(sample: Int) throws {
        let data = try Self.data(sample)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let animation = try #require(AnimatedWebP(data, maxPixel: 512))
        #expect(animation.count == 6 && CGImageSourceGetCount(source) == 6)
        // In order, and then back and forth.
        for index in [0, 1, 2, 3, 4, 5, 2, 4, 0, 5] {
            let mine = try pixels(#require(animation.image(at: index)))
            let system = try pixels(#require(CGImageSourceCreateImageAtIndex(source, index, nil)))
            #expect(mine.count == system.count)
            #expect(zip(mine, system).allSatisfy { abs(Int($0) - Int($1)) <= 2 }, "frame \(index)")
        }
    }

    /// Asked for a frame by its number, ImageIO draws all the ones before it again, and a long GIF got
    /// slower with every frame.
    @Test func aFrameDrawsOnlyWhatIsNew() throws {
        let animation = try #require(AnimatedWebP(Self.data(0), maxPixel: 512))
        for index in 0..<6 { _ = animation.image(at: index) }
        #expect(animation.decodedFrames == 6)
        // The one that is shown needs no drawing, and an earlier one starts again.
        _ = animation.image(at: 5)
        #expect(animation.decodedFrames == 6)
        _ = animation.image(at: 1)
        #expect(animation.decodedFrames == 8)
        // Another view of the same GIF does not disturb this one.
        let other = animation.copy()
        _ = other.image(at: 4)
        _ = animation.image(at: 2)
        #expect(animation.decodedFrames == 9 && other.decodedFrames == 5)
    }

    @Test func aLargeOneIsMadeSmaller() throws {
        let animation = try #require(AnimatedWebP(Self.data(1), maxPixel: 12))
        let image = try #require(animation.image(at: 3))
        #expect(image.width == 12 && image.height == 12)
    }

    @Test func damagedFilesAreRefused() throws {
        #expect(AnimatedWebP(Data(), maxPixel: 64) == nil)
        #expect(AnimatedWebP(Data("RIFF....WEBPVP8X".utf8), maxPixel: 64) == nil)
        let data = try Self.data(0)
        // Cut off or changed anywhere, it may show less but has to come back.
        for end in stride(from: 1, to: data.count, by: 7) {
            if let cut = AnimatedWebP(data.prefix(end), maxPixel: 64) { _ = cut.image(at: cut.count - 1) }
            var changed = data
            changed[end] ^= 0xFF
            if let odd = AnimatedWebP(changed, maxPixel: 64) { _ = odd.image(at: odd.count - 1) }
        }
    }

    @Test func thePipelinePlaysItFrameByFrame() async throws {
        let decoded = try #require(MediaPipeline.decode(Self.data(0), maxPixel: 64, animated: true, keptBytes: 0))
        let stream = try #require(decoded.stream)
        #expect(stream.delays.map { ($0 * 100).rounded() } == [4, 5, 6, 7, 8, 9])
        let animation = try #require(AnimatedWebP(Self.data(0), maxPixel: 64))
        for index in [1, 2, 5] {
            let frame = try #require(await stream.frame(index))
            #expect(try pixels(frame) == pixels(#require(animation.image(at: index))))
        }
        stream.rest()
        #expect(await stream.frame(1) != nil)
        #expect(MediaPipeline.decode(try Self.data(0), maxPixel: 64, animated: false)?.isAnimated == false)
    }
}
