import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Scaled image coverage")
struct ScaledImagePaintTests {
    private func scene(_ element: El<Void>, _ width: Int, _ height: Int, srgb: Bool = true) -> RenderFrame {
        let runtime = Runtime(state: (), viewport: Vec2(Float(width), Float(height)), pixelScale: 1) { _, _ in element }
        runtime.setSrgbBlend(srgb)
        return runtime.renderFrame(at: 0)
    }

    private func raster(_ frame: RenderFrame) throws -> [UInt8] {
        var target = CpuBootTarget(width: frame.width, height: frame.height)
        _ = try CpuBoot.paint(CpuBootScene(frame: frame), into: &target, threads: 1)
        return target.toRGBA8Tight()
    }

    private func line(_ width: Int, _ height: Int) -> RenderFrame {
        let s = Float(height) / 128
        let shape = Shape().line(Vec2(16 * s, 56 * s), Vec2(240 * s, 72 * s),
                                 width: 3 * s, cap: .round, color: .white)
        return scene(el().sizeFull().bg(.black).shape(shape), width, height)
    }

    private func meanCoverage(_ bytes: [UInt8]) -> Double {
        var coverage = 0
        for row in 0..<128 {
            for column in 48..<208 { coverage += Int(bytes[(row * 256 + column) * 4]) }
        }
        return Double(coverage) / (255 * 160)
    }

    private func variants(_ rgba: [UInt8], width: Int, height: Int) throws -> [Pixels] {
        let straight = Pixels.fromRGBA(width: UInt32(width), height: UInt32(height), rgba: rgba)
        let decoded = ImageCache().rgba(width: UInt32(width), height: UInt32(height), data: rgba)
        let size = try decoded.wait().get()
        #expect(size.0 == width && size.1 == height)
        return [straight, decoded.pixels]
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @MainActor private func verifyReadback(_ frame: RenderFrame, cpu: [UInt8]?, fast: Bool) throws -> [UInt8] {
        var pixels: [UInt8] = []
        try withTestGLTarget { renderer, capture in
            try renderer.prepareFrameProgram()
            if fast {
                renderer.preparePinned(.imageFast)
                renderer.pinnedPrograms.forceSplit = true
            }
            func draw() throws -> [UInt8] {
                renderer.releaseDamageCopy()
                return try capture(frame.width, frame.height) { try renderer.draw(frame) }.rgba
            }
            func compare(_ a: [UInt8], _ b: [UInt8]) {
                let drift = CpuBootDriftMeter.drift(
                    .rgba(a, width: frame.width, height: frame.height),
                    .rgba(b, width: frame.width, height: frame.height)
                )
                #expect(drift.max <= 1)
            }
            renderer.pinnedPrograms.enabled = []
            pixels = try draw()
            if let cpu { compare(pixels, cpu) }
            if fast {
                let image = try #require(frame.instances.first { $0.params.y == KIND_IMAGE })
                #expect([RunKind.fastImage, .fastImageLarge].contains(RunKind.of(image)))
                renderer.pinnedPrograms.enabled = .imageFast
                let optimized = try draw()
                #expect(renderer.pinnedDraws(.imageFast) > 0)
                compare(optimized, pixels)
                if frame.width == 256 { #expect(abs(meanCoverage(optimized) - 3) <= 0.1) }
            }
        }
        return pixels
    }
    #endif

    @MainActor @Test func interpolationUsesTheTargetBlendSpace() throws {
        for alpha: UInt8 in [255, 128] {
            let rgba: [UInt8] = [255, 255, 255, alpha, 0, 0, 0, 255]
            let expected = alpha == 255 ? 128 : 64
            func midpoint(_ bytes: [UInt8], _ value: Int) {
                let start = (8 * 32 + 15) * 4
                for i in 0..<3 { #expect(abs(Int(bytes[start + i]) - value) <= 1) }
            }
            for (index, image) in try variants(rgba, width: 2, height: 1).enumerated() {
                let content: El<Void> = el().sizeFull().bg(.black).child(
                    el().absolute(x: 0, y: 0).size(31, 16).pixels(image)
                )
                let encoded = scene(content, 32, 16)
                let cpu = try raster(encoded)
                midpoint(cpu, expected)
                #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
                midpoint(try verifyReadback(encoded, cpu: cpu, fast: index == 1), expected)
                if alpha == 255 {
                    let linear = scene(content, 32, 16, srgb: false)
                    midpoint(try verifyReadback(linear, cpu: nil, fast: index == 1), 188)
                }
                #endif
            }
        }
    }

    @MainActor @Test func upscaledRasterLineRetainsVectorCoverage() throws {
        let vector = line(256, 128)
        let vectorPixels = try raster(vector)
        let vectorMean = meanCoverage(vectorPixels)
        #expect(abs(vectorMean - 3) <= 0.1)
        #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
        let direct = try verifyReadback(vector, cpu: nil, fast: false)
        let gpuMean = meanCoverage(direct)
        #endif
        let small = try raster(line(200, 100))
        for (index, image) in try variants(small, width: 200, height: 100).enumerated() {
            let scaled = scene(el().sizeFull().bg(.black).pixels(image), 256, 128)
            let pixels = try raster(scaled)
            #expect(abs(meanCoverage(pixels) - vectorMean) <= 0.1)
            #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
            let readback = try verifyReadback(scaled, cpu: pixels, fast: index == 1)
            #expect(abs(meanCoverage(readback) - gpuMean) <= 0.1)
            #endif
        }
    }

    #if os(Linux) && canImport(CRuneDesktopImages)
    @Test func optInLargePanoramaDecodeReachesRuntime() throws {
        let color: [UInt8] = [30, 140, 220, 255]
        let pixel = color.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        let bytes = Array(repeating: pixel, count: 9_000 * 90).withUnsafeBytes { Array($0) }
        let png = try PortablePNG.encode(width: 9_000, height: 90, rgba: bytes)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try png.write(to: path)
        defer { try? FileManager.default.removeItem(at: path) }
        let cache = ImageCache()
        #expect(throws: ImageLoadError.self) { try cache.fileScaled(path, sizePt: 450, scale: 1).wait().get() }
        let limits = ImageLimits.new().withMaxSourceSide(16_384)
        let result = cache.fileScaledWithLimits(path, sizePt: 450, scale: 1, limits: limits)
        let size = try result.wait().get()
        #expect(size.0 == 450 && size.1 == 5)
        let output = scene(el().size(450, 5).pixels(result.pixels), 450, 20)
        #expect(output.instances.contains { $0.params.y == KIND_IMAGE })
        let painted = try raster(output)
        #expect(painted.prefix(4) == color[...])
        #expect(painted[8996..<9000] == color[...])
    }
    #endif
}
