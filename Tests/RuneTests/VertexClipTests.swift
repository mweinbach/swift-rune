import RuneRef
import Testing
@testable import Rune

@Suite("Vertex clipping")
struct VertexClipTests {
    private typealias V = SIMD4<Float>

    // Independent model of the pre-projection reduction in the three vertex shaders.
    private func visible(_ item: RenderInstance) -> V {
        let kind = item.params.y
        var grow = 1 + item.params.z * 2
        if kind == KIND_SHADOW { grow = item.params.z * 3 + 1 }
        if kind == KIND_GLYPH { grow = 0 }
        if kind == KIND_INSET || (5...9).contains(kind) { grow = 1 }
        let r = item.rect, c = item.clip
        var q = V(r.x - grow, r.y - grow, r.x + r.z + grow, r.y + r.w + grow)
        if kind <= KIND_SHADOW && item.uv.z < 0 {
            q.x = max(q.x, r.x + item.uv.x)
            q.y = max(q.y, r.y + item.uv.y)
            q.z = max(q.x, min(q.z, r.x - item.uv.z))
            q.w = max(q.y, min(q.w, r.y + item.uv.w))
        }
        if (kind == KIND_GLYPH && item.params.x != 0) || (kind == KIND_LAYER && item.border.y != 0) { return q }
        for lane in 0..<4 where (c[lane].bitPattern & 0x7f80_0000) >= 0x7100_0000 || !q[lane].isFinite { return q }
        if c.z <= c.x || c.w <= c.y { return V(q.x, q.y, q.x, q.y) }
        let x = max(q.x, c.x - 1), y = max(q.y, c.y - 1)
        let right = min(q.z, c.z + 1), bottom = min(q.w, c.w + 1)
        return right > x && bottom > y ? V(x, y, right, bottom) : V(x, y, x, y)
    }

    @Test func preservesFringeAndSkipsRotatedOrUnboundedVertices() {
        var card = RenderInstance(rect: [10, 10, 400, 300], clip: [50, 60, 180, 140])
        #expect(visible(card) == V(49, 59, 181, 141))
        for clip: V in [[500, 500, 600, 600], [70, 60, 70, 140], [75, 60, 70, 140], [50, 100, 80, 80]] {
            card.clip = clip
            let q = visible(card)
            #expect(q.x == q.z && q.y == q.w)
        }
        for x: Float in [.nan, .infinity, -.infinity, .greatestFiniteMagnitude, .init(bitPattern: 0x7100_0000)] {
            card.clip = [x, 60, 180, 140]
            #expect(visible(card) == V(9, 9, 411, 311))
        }
        card.clip = [50, 60, 180, 140]
        card.rect.x = .nan
        let bad = visible(card)
        #expect(bad.x.isNaN && bad.z.isNaN)
        var glyph = RenderInstance(rect: [40, 40, 32, 16], params: [0.4, KIND_GLYPH, 0, 1], clip: [48, 44, 60, 52])
        #expect(visible(glyph) == V(40, 40, 72, 56))
        glyph.params.x = 0
        #expect(visible(glyph) == V(47, 43, 61, 53))
        let layer = RenderInstance.beginLayer(bounds: [20, 20, 100, 80], clip: [40, 30, 90, 70])
        #expect(visible(layer) == V(39, 29, 91, 71))
        #expect(visible(layer.turned(angle: 0.25, pivot: [50, 50])) == V(19, 19, 121, 101))
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    private func compare(clipped: Frame, full: Frame, background: Frame, clip: V, inset: Int = 2) {
        for y in 0..<clipped.height {
            for x in 0..<clipped.width {
                let inside = x >= Int(clip.x.rounded(.up)) + inset && x < Int(clip.z.rounded(.down)) - inset
                    && y >= Int(clip.y.rounded(.up)) + inset && y < Int(clip.w.rounded(.down)) - inset
                let outside = x < Int(clip.x.rounded(.down)) - 1 || x >= Int(clip.z.rounded(.up)) + 1
                    || y < Int(clip.y.rounded(.down)) - 1 || y >= Int(clip.w.rounded(.up)) + 1
                if !inside && !outside { continue }
                let start = (y * clipped.width + x) * 4
                let bytes = start..<(start + 4)
                let reference = inside ? full : background
                if !clipped.rgba[bytes].elementsEqual(reference.rgba[bytes]) {
                    Issue.record("Pixel at (\(x), \(y)) changed \(inside ? "inside" : "outside") the clip")
                    return
                }
            }
        }
    }

    @MainActor @Test func primitiveAndTurnedLayerReadback() throws {
        let width = 192, height = 160
        let clear = V(16, 20, 32, 255) / 255
        var glyphs = [UInt8](repeating: 0, count: 32 * 32)
        for y in 2..<22 {
            for x in 2..<22 { glyphs[(y + 4) * 32 + x + 4] = UInt8((x * 11 + y * 7) % 200 + 55) }
        }
        var images: [UInt8] = []
        for y in 0..<16 {
            for x in 0..<16 {
                let a = y < 12 ? 255 : 180
                images += [UInt8(x * 16 * a / 255), UInt8(y * 16 * a / 255), UInt8((255 - x * 12) * a / 255), UInt8(a)]
            }
        }
        let soft = V(14, 12, 74, 56), corners = V(104, 14, 172, 68)
        let radius = packClipRadii(clip: corners, radii: .init(repeating: -12))
        let visible: [RenderInstance] = [
            .init(rect: [4, 4, 96, 68], radii: .init(repeating: 10), fill: [0.22, 0.48, 0.85, 0.95],
                  border: [0.92, 0.95, 1, 1], params: [2, KIND_RECT, 0, 0.95], clip: soft,
                  fade: packFade(width: [8, 6, 8, 6], origin: soft, clip: soft)),
            .init(rect: [96, 8, 84, 68], radii: .init(repeating: 10), fill: [0, 0, 0, 0.65],
                  params: [0, KIND_SHADOW, 8, 1], clip: corners, fade: [0, 0, 0, radius]),
            .init(rect: [8, 82, 76, 64], radii: .init(repeating: 6), fill: [0, 0, 0, 1],
                  params: [0, KIND_IMAGE, 1, 1], uv: [0, 0, 16, 16], clip: [20.3, 90.6, 72.7, 136.4]),
            .init(rect: [96, 86, 24, 24], fill: [0.95, 0.9, 0.25, 1],
                  params: [0, KIND_GLYPH, 0, 1.2], uv: [4, 4, 0, 0], clip: [102, 90, 118, 106]),
            .init(rect: [132, 88, 36, 20], fill: [0.35, 0.95, 0.65, 1],
                  params: [0.45, KIND_GLYPH, 0, 1.2], uv: [4, 4, 24, 24], clip: [138, 86, 164, 110])
        ]
        let invalid: [V] = [[250, 250, 300, 300], [90, 40, 90, 120], [120, 40, 80, 120]]
        let hidden = invalid.map {
            RenderInstance(rect: [10, 10, 170, 140], fill: [1, 0, 1, 1], params: [0, KIND_RECT, 0, 1], clip: $0)
        }
        try withTestGLTarget { renderer, capture in
            func draw(_ commands: [RenderInstance]) throws -> Frame {
                let frame = RenderFrame(
                    width: width, height: height, srgbBlend: true, clearColor: clear,
                    glyphs: R8Atlas(width: 32, height: 32, texels: glyphs),
                    images: RGBA8Atlas(width: 16, height: 16, texels: images), instances: commands
                )
                renderer.releaseDamageCopy()
                return try capture(width, height) { try renderer.draw(frame) }
            }
            let gpu = try draw(visible + hidden)
            let scene = CpuBootScene(
                instances: visible + hidden, glyphPages: [glyphs], glyphPageWidth: 32, glyphPageHeight: 32,
                images: [.init(width: 16, data: images)], size: (width, height), clear: clear, srgbBlend: true
            )
            var cpu = CpuBootTarget(width: width, height: height)
            _ = try CpuBoot.paint(scene, into: &cpu, threads: 1)
            let drift = CpuBootDriftMeter.drift(.rgba(gpu.rgba, width: width, height: height),
                                                 .bgra(cpu.pixels, width: width, height: height))
            #expect(drift.max <= 2)
            let blank = try draw(hidden)
            #expect(blank.rgba.enumerated().allSatisfy { $0.element == [16, 20, 32, 255][$0.offset % 4] })
            let clip = V(36, 28, 124, 108)
            for angle: Float in [0, 0.35] {
                func layer(_ crop: V) -> [RenderInstance] {
                    let marker = RenderInstance.beginLayer(bounds: [20, 20, 120, 100], clip: crop, spec: .init(opacity: 0.85))
                    return [
                        marker.turned(angle: angle, pivot: [80, 70]),
                        .init(rect: [28, 28, 104, 84], radii: .init(repeating: 8), fill: [0.85, 0.35, 0.25, 1],
                              params: [0, KIND_RECT, 0, 1]),
                        .endLayer()
                    ]
                }
                compare(clipped: try draw(layer(clip)), full: try draw(layer(NO_CLIP)), background: blank, clip: clip)
            }
        }
    }

    @MainActor @Test func specializedImageAndBackdropKeepInteriorCoordinates() throws {
        let width = 160, height = 128
        var pixels: [UInt8] = []
        for i in 0..<256 {
            let red = UInt8(i % 16 * 16), green = UInt8(i / 16 * 16)
            pixels.append(contentsOf: [red, green, UInt8(255 - i), 255])
        }
        try withTestGLTarget { renderer, capture in
            func draw(_ list: [RenderInstance]) throws -> Frame {
                let frame = RenderFrame(width: width, height: height, srgbBlend: true, clearColor: [0.1, 0.14, 0.2, 1],
                                        images: RGBA8Atlas(width: 16, height: 16, texels: pixels), instances: list)
                renderer.releaseDamageCopy()
                return try capture(width, height) { try renderer.draw(frame) }
            }
            try renderer.prepareFrameProgram()
            renderer.preparePinned(.imageFast)
            renderer.pinnedPrograms.forceSplit = true
            let clip = V(36.25, 28.75, 116.5, 92.25)
            var image = RenderInstance(rect: [8, 8, 144, 112], fill: [0, 0, 0, 1], params: [0, KIND_IMAGE, 1, 1],
                                       uv: [0, 0, 16, 16])
            let plain = try draw([image])
            image.clip = clip
            image.fade.w = packClipRadii(clip: clip, radii: .init(repeating: 10))
            #expect(RunKind.of(image) == .fastImageLarge)
            renderer.pinnedPrograms.enabled = []
            let general = try draw([image])
            renderer.pinnedPrograms.enabled = .imageFast
            let fast = try draw([image])
            #expect(renderer.pinnedDraws(.imageFast) > 0)
            let diff = CpuBootDriftMeter.drift(.rgba(general.rgba, width: width, height: height),
                                                .rgba(fast.rgba, width: width, height: height))
            #expect(diff.max <= 1)
            compare(clipped: fast, full: plain, background: try draw([]), clip: clip, inset: 10)
            let stripes = stride(from: 0, to: width, by: 8).map { x in
                let fill: V = x % 16 == 0 ? [0.9, 0.2, 0.15, 1] : [0.15, 0.85, 0.3, 1]
                return RenderInstance(rect: [Float(x), 0, 8, Float(height)], fill: fill, params: [0, KIND_RECT, 0, 1])
            }
            var blur = RenderInstance(rect: [12, 10, 136, 108], radii: .init(repeating: 8),
                                      fill: [0, 0, 0, 1], params: [8, KIND_BACKDROP_BLUR, 0, 1])
            let original = try draw(stripes)
            let blurred = try draw(stripes + [blur])
            #expect(!blurred.rgba.elementsEqual(original.rgba))
            blur.clip = [36, 24, 124, 100]
            compare(clipped: try draw(stripes + [blur]), full: blurred, background: original, clip: blur.clip)
            blur.clip = [220, 210, 300, 300]
            let hidden = try draw(stripes + [blur])
            #expect(hidden.rgba.elementsEqual(original.rgba))
        }
    }
    #endif
}
