import RuneRef
import Testing
@testable import Rune
#if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
import CRuneGL
#endif

@Suite("Image placement through folded layers")
struct WrappedOpacityTests {
    private func paint(_ alpha: Float) -> RenderFrame {
        var bytes = [UInt8]()
        for y: UInt8 in 0..<4 {
            for x: UInt8 in 0..<4 {
                bytes += [x * 75 + 20, y * 75 + 20, 40, 255]
            }
        }
        let image = Pixels.fromRGBA(width: 4, height: 4, rgba: bytes)
        let runtime = Runtime(state: alpha, viewport: Vec2(96, 24), pixelScale: 1) { opacity, _ in
            func panel(_ wrap: PixelsWrap?) -> El<Float> {
                let base: El<Float> = el().size(24, 24)
                let tiled = wrap.map { base.pixelsWrap(image, rect: [8, 8, 8, 8], $0) }
                    ?? base.pixelsTile(image, tile: [8, 8])
                return el().size(24, 24).layerOpacity(opacity).child(tiled.imageFilter(.nearest))
            }
            return row().size(96, 24).children([panel(nil), panel(.repeat), panel(.mirror), panel(.extend)])
        }
        var frame = runtime.renderFrame(at: 0)
        frame.clearColor = .zero
        frame.srgbBlend = true
        return frame
    }

    private func cpu(_ frame: RenderFrame) throws -> [UInt8] {
        var target = CpuBootTarget(width: frame.width, height: frame.height)
        _ = try CpuBoot.paint(CpuBootScene(frame: frame), into: &target, threads: 1)
        return target.toRGBA8Tight()
    }

    /// The tile covers eight device pixels per axis. In the last two
    /// panels the central eight pixels are the unreflected source tile.
    private func texel(_ position: Int, panel: Int) -> Int {
        if panel < 2 { return position % 8 / 2 }
        if panel == 3 { return min(7, max(0, position - 8)) / 2 }
        if position < 8 { return (7 - position) / 2 }
        if position >= 16 { return (23 - position) / 2 }
        return (position - 8) / 2
    }

    private func maxDifference(_ a: [UInt8], _ b: [UInt8], half: Bool = false) -> Int {
        guard a.count == b.count else { return .max }
        var maximum = 0
        for i in a.indices {
            let expected = half ? (Int(a[i]) + 1) / 2 : Int(a[i])
            maximum = max(maximum, abs(Int(b[i]) - expected))
        }
        return maximum
    }

    @Test func singleImageLayersFoldWithoutMovingTexels() throws {
        let full = paint(1), faded = paint(0.5)
        #expect(!faded.instances.contains(where: { $0.params.y == KIND_LAYER || $0.params.y == KIND_LAYER_END }))
        let a = full.instances.filter { $0.params.y == KIND_IMAGE }
        let b = faded.instances.filter { $0.params.y == KIND_IMAGE }
        try #require(a.count == 4 && b.count == 4)
        for (x, y) in zip(a, b) {
            #expect(y.border == x.border)
            #expect(y.params == x.params)
            #expect(y.fill == x.fill * 0.5)
            #expect(y.uv == x.uv)
        }
        let source = try cpu(full)
        let scaled = try cpu(faded)
        var reference = [UInt8]()
        for y in 0..<24 {
            for x in 0..<96 {
                let u = texel(x % 24, panel: x / 24), v = texel(y, panel: x / 24)
                reference += [UInt8(u * 75 + 20), UInt8(v * 75 + 20), 40, 255]
            }
        }
        #expect(maxDifference(reference, source) <= 1)
        #expect(maxDifference(reference, scaled, half: true) <= 1)
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @MainActor @Test func wrappedImageFadesAtEveryPixelInBothBlendSpaces() throws {
        let full = paint(1), faded = paint(0.5)
        let reference = try cpu(faded)
        try withTestGLTarget { renderer, capture in
            let handle = try #require(renderer.handle)
            // Read premultiplied components directly in the chosen blend
            // space before the compositor divides by alpha for display.
            rune_gl_capture_target(handle, 1, 0, 0)
            defer { rune_gl_capture_target(handle, 0, 0, 0) }
            func read(_ frame: RenderFrame, srgb: Bool) throws -> [UInt8] {
                var input = frame
                input.srgbBlend = srgb
                return try capture(input.width, input.height) { try renderer.draw(input) }.rgba
            }
            for srgb in [true, false] {
                let a = try read(full, srgb: srgb), b = try read(faded, srgb: srgb)
                #expect(maxDifference(a, b, half: true) <= 2)
                if srgb { #expect(maxDifference(reference, b) <= 1) }
            }
        }
    }
    #endif
}
