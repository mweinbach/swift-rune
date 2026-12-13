import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Verified opaque image filtering")
struct OpaqueImageBilinearTests {
    private func photo(_ alpha: UInt8) -> [UInt8] {
        var pixels: [UInt8] = []
        for y in 0..<16 {
            for x in 0..<24 {
                // Strong RGB changes near each gutter expose sampling of a neighbor.
                let red = UInt8((x * 149 + y * 67) % 217)
                let green = UInt8((x * 13 + y * 97) % 195 + 27)
                let blue = UInt8((x * 41 + y * 53) % 197)
                pixels += [red, green, blue, x < 12 ? 255 : alpha]
            }
        }
        return pixels
    }

    private func decode(_ data: [UInt8]) throws -> Pixels {
        let cached = ImageCache().rgba(width: 24, height: 16, data: data)
        _ = try cached.wait().get()
        return cached.pixels
    }

    @Test func onlyVerifiedOpaqueDecodedPixelsUseTheFastFlag() throws {
        #expect(IMAGE_FLAG_OPAQUE == 128)
        let data = photo(255)
        let raw = Pixels.fromRGBA(width: 24, height: 16, rgba: data)
        let sources = try [decode(data), decode(photo(96)), decode(photo(254)), raw]
        var atlas = ImageAtlas()
        for (index, pixels) in sources.enumerated() {
            for size: SIMD2<Float> in [[24, 16], [6, 4]] {
                let placement = atlas.place(pixels, drawnSize: size)
                let placed = try #require(placement)
                #expect(placed.opaque == (index == 0))
                #expect(placed.premultiplied == (index != 3))
            }
        }
        let ordinary = IMAGE_FLAG_PREMULTIPLIED | IMAGE_FLAG_OPAQUE
        let expected = [ordinary, IMAGE_FLAG_PREMULTIPLIED, IMAGE_FLAG_PREMULTIPLIED, 0]
        for filter in [ImageFilter.linear, .nearest] {
            let scene: El<Void> = row().sizeFull().children(sources.map { el().size(32, 32).pixels($0).imageFilter(filter) })
            let rt = Runtime(state: (), viewport: Vec2(128, 32), pixelScale: 1) { _, _ in scene }
            let marks = expected.map { $0 | (filter == .nearest ? IMAGE_FLAG_NEAREST : 0) }
            let reference = rt.frame(at: 0).primitives.filter { $0.kind == .image }
            #expect(reference.map { UInt32($0.params.z) } == marks)
            let instances = rt.renderFrame(at: 0).instances.filter { $0.params.y == KIND_IMAGE }
            #expect(instances.map { UInt32($0.params.z) } == marks)
        }
    }

    @Test func verifyEveryAuthoredMipAndRejectAnimatedOrCompressedPayloads() throws {
        let white = Data(repeating: 255, count: 16)
        let top = ImageMipLevel(width: 2, height: 2, rgba: white)
        let near = ImageMipLevel(width: 1, height: 1, rgba: Data([50, 80, 90, 254]))
        let allWhite = DecodedImage(id: "white", width: 2, height: 2, mips: [top])
        #expect(allWhite.opaque)
        #expect(GpuOnlyMeta(allWhite).opaque)
        let mixed = DecodedImage(id: "mixed", width: 2, height: 2, mips: [top, near])
        #expect(!mixed.opaque)
        #expect(!GpuOnlyMeta(mixed).opaque)
        let frame = AnimatedImageFrame(width: 2, height: 2, rgba: white, durationSeconds: 0.04)
        let animated = DecodedImage(id: "animated", width: 2, height: 2, mips: [], frames: [frame, frame])
        #expect(!animated.opaque)
        let compressed = Blocks(format: .bc7, size: [4, 4], levels: [Array(repeating: 255, count: 16)])
        let block = try DecodedImage(id: "block", blocks: compressed)
        #expect(!block.opaque)
    }

    private func exactSample(_ data: [UInt8], _ x: Int, _ y: Int, _ c: Int) -> Double {
        let sx = max(0, min(23, (Double(x) + 0.5) * 24 / 128 - 0.5))
        let sy = max(0, min(15, (Double(y) + 0.5) * 16 / 64 - 0.5))
        let x0 = Int(sx), y0 = Int(sy)
        let tx = sx - Double(x0), ty = sy - Double(y0)
        func row(_ yy: Int) -> Double {
            let i = (yy * 24 + x0) * 4 + c
            let right = x0 == 23 ? i : i + 4
            return Double(data[i]) * (1 - tx) + Double(data[right]) * tx
        }
        return row(y0) * (1 - ty) + row(min(y0 + 1, 15)) * ty
    }

    @MainActor @Test func filteringClampsToThePhotoWithNoNeighborBleed() throws {
        let bytes = photo(255)
        let images = try [decode(bytes), decode(photo(96)), decode(photo(254))]
        let scene: El<Void> = row().sizeFull().bg(.black).children(images.map {
            el().size(128, 64).pixels($0).imageFilter(.linear)
        })
        let runtime = Runtime(state: (), viewport: Vec2(384, 64), pixelScale: 1) { _, _ in scene }
        runtime.setSrgbBlend(true)
        let frame = runtime.renderFrame(at: 0)
        let photoInstances = frame.instances.filter { $0.params.y == KIND_IMAGE }
        try #require(photoInstances.count == 3)
        func verify(_ rgba: [UInt8]) {
            var worst = 0.0
            for y in 0..<64 {
                for x in 0..<128 {
                    for channel in 0..<3 {
                        let sample = Double(rgba[(y * 384 + x) * 4 + channel])
                        worst = max(worst, abs(sample - exactSample(bytes, x, y, channel)))
                    }
                }
            }
            #expect(worst <= 1.01)
        }
        var target = CpuBootTarget(width: 384, height: 64)
        _ = try CpuBoot.paint(CpuBootScene(frame: frame), into: &target, threads: 1)
        let cpu = target.toRGBA8Tight()
        verify(cpu)

        #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
        try withTestGLTarget { renderer, capture in
            try renderer.prepareFrameProgram()
            renderer.preparePinned(.imageFast)
            renderer.pinnedPrograms.forceSplit = true
            func draw() throws -> [UInt8] {
                renderer.releaseDamageCopy()
                return try capture(384, 64) { try renderer.draw(frame) }.rgba
            }
            renderer.pinnedPrograms.enabled = []
            let regular = try draw()
            renderer.pinnedPrograms.enabled = .imageFast
            let fast = try draw()
            #expect(renderer.pinnedDraws(.imageFast) > 0)
            #expect(regular == fast)
            verify(fast)
            let drift = CpuBootDriftMeter.drift(.rgba(cpu, width: 384, height: 64), .rgba(fast, width: 384, height: 64))
            #expect(drift.max <= 2)
        }
        #endif
    }
}
