import Foundation
import Testing
import RuneMotion
import RuneRef
@testable import Rune

@Suite("Image placement and source coordinates")
struct ImagePlacementExactTests {
    @Test func exactSizeAvoidsSnapSliversForEveryAnchorAndBothAdjacentHeights() {
        let anchors: [Align] = [.start, .center, .end]
        for box in [SIMD4<Float>(8, 118, 590, 331), SIMD4(8, 117, 590, 332)] {
            for x in anchors {
                for y in anchors {
                    let result = ImagePlacement.fitInExact(
                        .fit, place: .anchored(x, y), rect: box, exactSize: SIMD2(590, 331.875),
                        size: (1920, 1080)
                    )
                    #expect(result.rect == box)
                    #expect(result.uvWindow == SIMD4(0, 0, 1, 1))
                }
            }
        }
        let letterboxed = ImagePlacement.fitInExact(
            .fit, rect: SIMD4(0, 0, 100, 100), exactSize: SIMD2(100, 100), size: (100, 99)
        )
        #expect(letterboxed.rect == SIMD4(0, 1, 100, 99))
        let continuous = ImagePlacement.fitIn(
            .fit, rect: SIMD4(0, 0, 50, 50), size: (100, 99), snapWeight: 0
        )
        #expect(continuous.rect == SIMD4(0, 0.25, 50, 49.5))
        let fractional = ImagePlacement.fitInExact(
            .fit, rect: SIMD4(8, 117.8, 590, 331.4), exactSize: SIMD2(590, 331.875), size: (1920, 1080)
        )
        #expect(fractional.rect == SIMD4(8, 117.8, 590, 331.4))
        for width in [Float(589), 590] {
            let result = ImagePlacement.fitInExact(
                .fit, rect: SIMD4(10, 20, width, 442), exactSize: SIMD2(589.4, 442.05), size: (1920, 1080)
            )
            #expect(result.rect == SIMD4(10, 75, width, 332))
        }
    }

    @Test func quantizedDeviceEdgesCoverMatchingAspectDuringTranslation() {
        func quantize(_ x: Float) -> Float { (x * 64).rounded() / 64 }
        func edge(_ x: Float) -> Float { (quantize(x) + 0.5).rounded(.down) }
        let sizes: [(UInt32, UInt32)] = [(1920, 1080), (1080, 1920), (2560, 1080), (2000, 200),
                                          (200, 2000), (317, 113), (1919, 1079)]
        for size in sizes {
            for scale in [Float(1), 1.25, 1.3333334, 1.5, 1.75, 2, 2.25, 3] {
                for width in [Float(17), 33, 55.5, 99, 101.3, 333.33, 590, 591, 777.125] {
                    let height = width * Float(size.1) / Float(size.0)
                    for step in 0..<10 {
                        let ox = Float(step) * 0.11, oy = Float((step * 3 + 2) % 10) * 0.11
                        let x0 = quantize(ox * scale), y0 = quantize(oy * scale)
                        let x1 = quantize((ox + width) * scale), y1 = quantize((oy + height) * scale)
                        let snapped = SIMD4(edge(x0), edge(y0), edge(x1) - edge(x0), edge(y1) - edge(y0))
                        guard snapped.z > 0 && snapped.w > 0 else { continue }
                        let result = ImagePlacement.fitInExact(
                            .fit, rect: snapped, exactSize: SIMD2(x1 - x0, y1 - y0), size: size
                        )
                        if result.rect != snapped || result.uvWindow != SIMD4(0, 0, 1, 1) {
                            Issue.record("Unexpected sliver for \(size) at \(scale)× in \(snapped) with \(result.rect)")
                            return
                        }
                    }
                }
            }
        }
    }

    @Test func fitAndSourcePointsUseTheSamePhysicalGrid() throws {
        let box = SIMD2<Float>(100, 100)
        let fit = try #require(SurfaceFit.fit.placement(elementSize: box, imageSize: (300, 100), scale: 2))
        #expect(fit.rect == SIMD4(0, 33.5, 100, 33.5))
        let upper = SurfaceFit.fit.sourcePoint(SIMD2(50, 33.5), elementSize: box, imageSize: (300, 100), scale: 2)
        #expect(upper == SIMD2(150, 0))
        let unscaled = SurfacePlace.centered.withUnscaled(true)
        let native = try #require(SurfaceFit.stretch.placement(unscaled, elementSize: box, imageSize: (51, 31)))
        #expect(native.rect == SIMD4(25, 35, 51, 31))
        let upperRight = SurfaceFit.stretch.sourcePoint(
            SIMD2(101, 10), place: unscaled, elementSize: box, imageSize: (51, 31), clamped: true
        )
        #expect(upperRight == SIMD2(51, 0))
        let crop = SurfaceFit.fill.sourcePoint(.zero, place: .anchored(.end, .start), elementSize: box,
                                                imageSize: (300, 100))
        #expect(abs((crop?.x ?? 0) - 200) < 0.0001)
        #expect(SurfaceFit.fill.sourcePoint(SIMD2(.nan, 0), elementSize: box, imageSize: (20, 10)) == nil)
        #expect(SurfaceFit.fit.placement(elementSize: box, imageSize: (1, 0)) == nil)
        #expect(SurfaceFit.fit.placement(elementSize: box, imageSize: (1, 1), scale: .infinity) == nil)
    }

    @Test func wrapAndFilterSelectTheCorrectMipAndFlagsForBothPainters() throws {
        let pixels = Pixels()
        let rgba = Data(repeating: 255, count: 8 * 8 * 4)
        pixels.setDecoded(.init(id: "tiles", width: 8, height: 8, mips: [],
                                frames: [.init(width: 8, height: 8, rgba: rgba, durationSeconds: 0)]))
        for filter in [ImageFilter.linear, .nearest] {
            let runtime = Runtime(state: (), viewport: Vec2(16, 16), pixelScale: 1) { _, _ in
                el().size(16, 16).pixelsWrap(pixels, rect: [1, 2, 2, 2], .mirror)
                    .imageFilter(filter).pixelsTint(.white)
            }
            let reference = runtime.frame(at: 0)
            let primitive = try #require(reference.primitives.first { $0.kind == .image })
            let gpu = runtime.renderFrame(at: 0)
            let instance = try #require(gpu.instances.first { $0.params.y == KIND_IMAGE })
            #expect(primitive.border == SIMD4(1, 2, 2, 2) && instance.border == primitive.border)
            #expect(primitive.params.w == Float(IMAGE_WRAP_MIRROR) && instance.params.w == primitive.params.w)
            let flags = IMAGE_FLAG_TINT | IMAGE_FLAG_PREMULTIPLIED | IMAGE_FLAG_OPAQUE
                | (filter == .nearest ? IMAGE_FLAG_NEAREST : 0)
            #expect(UInt32(primitive.params.z) == flags && UInt32(instance.params.z) == flags)
            let expectedWidth: Float = filter == .nearest ? 8 : 2
            #expect((primitive.uv.z - primitive.uv.x) * Float(reference.images.width) == expectedWidth)
            #expect(instance.uv.z - instance.uv.x == expectedWidth)
        }
    }
}
