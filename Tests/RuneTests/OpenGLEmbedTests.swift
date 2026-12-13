#if canImport(CRuneOffscreenGL) && (os(macOS) || os(Windows) || os(Linux))
import CRuneOffscreenGL
import Testing
import Rune

@Suite("Embedded OpenGL windows")
struct OpenGLEmbedTests {
    private final class DelegatingCompositor: Compositor {
        typealias State = Bool
        var drawsOwnContent = false
        var draws = 0
        func render(frame: CompositorFrame<Bool>) {
            draws += 1
            frame.drawUI()
        }
    }

    @Test @MainActor
    func delegatedPresentationReportsRetainedDamage() throws {
        var diagnostics = [CChar](repeating: 0, count: 512)
        let context = try #require(rune_offscreen_gl_open(&diagnostics, 512))
        defer { rune_offscreen_gl_close(context) }
        #if os(Linux)
        let gles = true
        #else
        let gles = false
        #endif
        let renderer = try OpenGLLayerRenderer(resolve: rune_offscreen_gl_proc, isGLES: gles)
        defer { renderer.close() }
        try #require(rune_offscreen_gl_bind(context, 320, 240) != 0)
        let delegate = DelegatingCompositor()
        let app = App(title: "Delegated", size: Vec2(320, 240), state: false) { on, _ in
            el().sizeFull().bg(.black).child(el().size(24, 24).bg(on ? .white : .black))
        }.compositor(delegate)
        let host = LayerHost(app: app, scale: 1)
        #expect(try renderer.draw(host, at: 0).drew)
        #expect(try renderer.draw(host, at: 0.01, forceRedraw: true).drew)
        // A forced unchanged GL presentation submits the synthetic damage pixel.
        #expect(host.runtime.frameDamage().presented == .rects([[0, 0, 1, 1]]))
        host.update { on, _ in on = true }
        #expect(try renderer.draw(host, at: 0.02).drew)
        guard case let .rects(damage) = host.runtime.frameDamage().presented else {
            Issue.record("A delegated button change should preserve renderer damage")
            return
        }
        #expect(!damage.isEmpty && damage.allSatisfy { $0[2] < 320 && $0[3] < 240 })
        #expect(delegate.draws == 3)
        delegate.drawsOwnContent = true
        #expect(try renderer.draw(host, at: 0.03, forceRedraw: true).drew)
        #expect(host.runtime.frameDamage().presented == .whole("whole"))
    }

    @Test @MainActor
    func closingALayerTrimsOnlySparesAndPreservesThePresentedFrame() throws {
        var diagnostics = [CChar](repeating: 0, count: 512)
        let context = try #require(rune_offscreen_gl_open(&diagnostics, 512))
        defer { rune_offscreen_gl_close(context) }
        #if os(Linux)
        let gles = true
        #else
        let gles = false
        #endif
        let renderer = try OpenGLLayerRenderer(resolve: rune_offscreen_gl_proc, isGLES: gles)
        defer { renderer.close() }
        try #require(rune_offscreen_gl_bind(context, 48, 32) != 0)
        let spec = AppSpec(size: Vec2(48, 32), state: true) { open, _ in
            var content: El<Bool> = el().sizeFull().cache().bg(Color(r: 0, g: 1, b: 0))
            if open {
                var card: El<Bool> = el().sizeFull().bg(Color(r: 1, g: 0, b: 0))
                for _ in 0..<6 { card = el().sizeFull().blur(1).child(card) }
                content = content.child(card)
            }
            return content
        }
        let host = try LayerHost(spec: spec, scale: 1, options: .default)
        #expect(try renderer.draw(host, at: 0).drew)
        host.update { open, tx in
            open = false
            tx.instant()
            tx.requestColdTrim()
        }
        #expect(try renderer.draw(host, at: 0.1).drew)
        let usage = try #require(host.runtime.gpuResourceUsage)
        #expect(usage.windowID == host.runtime.runtimeId)
        #expect(Int(usage.count(.layerTargetsSpare)) <= LayerPoolLimits.warmSpareTargets)
        #expect(usage.count(.layerTargetsRetained) > 0)
        var pixels = [UInt8](repeating: 0, count: 48 * 32 * 4)
        let byteCount = pixels.count
        try #require(rune_offscreen_gl_read(context, &pixels, byteCount) != 0)
        let center = (16 * 48 + 24) * 4
        #expect(Array(pixels[center..<(center + 4)]) == [0, 255, 0, 255])
        #expect(try renderer.draw(host, at: 0.2, forceRedraw: true).drew)
        #expect(renderer.layerStats().hits > 0)
    }

    @Test @MainActor
    func transparentHostClearsUnpaintedPixelsOnEveryAttachment() throws {
        var diagnostics = [CChar](repeating: 0, count: 512)
        let context = try #require(rune_offscreen_gl_open(&diagnostics, 512))
        defer { rune_offscreen_gl_close(context) }
        #if os(Linux)
        let gles = true
        #else
        let gles = false
        #endif
        let spec = AppSpec(size: Vec2(32, 24), state: true) { _, _ in
            el().sizeFull().child(el().size(8, 8).bg(.white))
        }
        let host = try LayerHost(spec: spec, scale: 1, options: .default.transparent())
        host.runtime.setFontSmoothing(.windfoilRgb)
        for n in [1, 2] {
            let renderer = try OpenGLLayerRenderer(resolve: rune_offscreen_gl_proc, isGLES: gles)
            defer { renderer.close() }
            let width = 32 * n, height = 24 * n
            host.resize(viewport: Vec2(32, 24), scale: Float(n))
            host.runtime.setSrgbBlend(n == 1)
            try #require(rune_offscreen_gl_bind(context, Int32(width), Int32(height)) != 0)
            #expect(try renderer.draw(host, at: Double(n)).drew)
            var bytes = [UInt8](repeating: 255, count: width * height * 4)
            let count = bytes.count
            try #require(rune_offscreen_gl_read(context, &bytes, count) != 0)
            let i = (height / 2 * width + width / 2) * 4
            #expect(Array(bytes[i..<i + 4]) == [0, 0, 0, 0])
            #expect(bytes.contains(255))
            #expect(host.runtime.subpixelOrder() == .flat)
        }
    }

    @Test @MainActor
    func hostDrawsIntoCallersFramebufferAndRedrawsAfterResize() throws {
        var diagnostics = [CChar](repeating: 0, count: 512)
        let context = try #require(rune_offscreen_gl_open(&diagnostics, 512))
        defer { rune_offscreen_gl_close(context) }
        #if os(Linux)
        let gles = true
        #else
        let gles = false
        #endif
        let renderer = try OpenGLLayerRenderer(resolve: rune_offscreen_gl_proc, isGLES: gles)
        defer { renderer.close() }
        let spec = AppSpec(size: Vec2(24, 16), state: false) { on, _ in
            el().sizeFull().cache().bg(on ? Color(r: 0, g: 1, b: 0, a: 1) : Color(r: 1, g: 0, b: 0, a: 1))
        }
        let host = try LayerHost(spec: spec, scale: 1, options: .default)
        func center(_ width: Int, _ height: Int) throws -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            let count = bytes.count
            try #require(rune_offscreen_gl_read(context, &bytes, count) != 0)
            let i = (height / 2 * width + width / 2) * 4
            return Array(bytes[i..<i + 4])
        }

        try #require(rune_offscreen_gl_bind(context, 24, 16) != 0)
        #expect(try renderer.draw(host, at: 0).drew)
        #expect(try center(24, 16) == [255, 0, 0, 255])
        let presented = try #require(host.runtime.frameDamage().presented)
        #expect(try !renderer.draw(host, at: 0.010).drew)
        #expect(host.runtime.frameDamage().presented == presented)

        host.update { on, _ in on = true }
        host.resize(viewport: Vec2(17, 11))
        try #require(rune_offscreen_gl_bind(context, 17, 11) != 0)
        #expect(try renderer.draw(host, at: 0.020).drew)
        #expect(try center(17, 11) == [0, 255, 0, 255])
        #expect(try renderer.draw(host, at: 0.030, forceRedraw: true).drew)
        #expect(renderer.layerStats().hits > 0)

        let replacement = try OpenGLLayerRenderer(resolve: rune_offscreen_gl_proc, isGLES: gles)
        defer { replacement.close() }
        replacement.setLayerCacheBudget(0)
        #expect(try replacement.draw(host, at: 0.040).drew)
        #expect(try center(17, 11) == [0, 255, 0, 255])
        #expect(replacement.layerStats().cachedBytes == 0)
        #expect(try renderer.draw(host, at: 0.050).drew)
        #expect(try center(17, 11) == [0, 255, 0, 255])
    }
}
#endif
