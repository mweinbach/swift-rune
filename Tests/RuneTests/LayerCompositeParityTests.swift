// crates/rune/src/runtime/{layer_tests,layer_cache_tests}.rs
#if canImport(Metal) || canImport(CRuneOffscreenGL)
import Foundation
import RuneMotion
import RuneRef
import Testing
@testable import Rune

@Suite("Isolated layers and resident material composites")
struct LayerCompositeParityTests {
    private let outer = SIMD4<Float>(4, 4, 24, 8)
    private let inner = SIMD4<Float>(8, 5, 12, 6)
    private let red = SIMD4<Float>(1, 0, 0, 1)
    private let blue = SIMD4<Float>(0, 0, 1, 1)
    private let green = SIMD4<Float>(0, 1, 0, 1)

    private func maximumDifference(_ a: Frame, _ b: Frame) -> Int {
        guard a.width == b.width, a.height == b.height else { return .max }
        return zip(a.rgba, b.rgba).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
    }

    private func checkPixel(_ frame: Frame, x: Int, y: Int, color: SIMD4<Float>) {
        let pixel = frame.pixel(x: x, y: y)
        for k in 0..<4 { #expect(abs(Int(pixel[k]) - Int((color[k] * 255).rounded())) <= 1) }
    }

    @Test @MainActor func nestedOpacityReusesOnlySubmittedUnchangedLayers() throws {
        let renderer = try OffscreenGPURenderer()
        try renderer.setLayerPrecision(.matchSurface)
        func nested(_ alpha: Float, _ color: SIMD4<Float>) -> RenderFrame {
            RenderFrame(width: 32, height: 16, srgbBlend: true, clearColor: SIMD4(0, 0, 0, 1), instances: [
                .beginLayer(bounds: outer, clip: NO_CLIP, spec: LayerSpec(opacity: alpha)),
                RenderInstance(rect: outer, fill: color),
                .beginLayer(bounds: inner, clip: NO_CLIP, spec: LayerSpec(opacity: 0.5)),
                RenderInstance(rect: inner, fill: green),
                .endLayer(), .endLayer(),
            ])
        }
        let first = nested(0.25, red)
        #if canImport(Metal)
        for _ in 0..<2 {
            try renderer.metal.prepare(frame: first, viewport: (32, 16)).get()
            for scope in 0..<2 {
                let target = try #require(renderer.metal.layersPool.targetEntry(at: scope))
                #expect(target.rendered == .zero)
            }
        }
        #endif
        let initial = try renderer.renderOffscreen(first)
        #expect(renderer.layerStats().extraPasses == 2)
        checkPixel(initial, x: 6, y: 8, color: SIMD4(0.25, 0, 0, 1))
        for alpha in [Float(0.5), 0.75] {
            let pixels = try renderer.renderOffscreen(nested(alpha, red))
            #expect(renderer.layerStats().extraPasses == 0)
            checkPixel(pixels, x: 6, y: 8, color: SIMD4(alpha, 0, 0, 1))
            checkPixel(pixels, x: 12, y: 8, color: SIMD4(alpha * 0.5, alpha * 0.5, 0, 1))
        }
        var frame = nested(0.8, red)
        frame.images = RGBA8Atlas(texels: [0, 0, 255, 255])
        _ = try renderer.renderOffscreen(frame)
        #expect(renderer.layerStats().extraPasses == 0)

        // Independent, unused pages are ignored by Swift's page-local receipts.
        frame.glyphs = R8Atlas(width: 12, height: 6, texels: Array(repeating: 255, count: 72))
        frame.instances[1].fill = blue
        let changed = try renderer.renderOffscreen(frame)
        #expect(renderer.layerStats().extraPasses == 1)
        checkPixel(changed, x: 6, y: 8, color: SIMD4(0, 0, 0.8, 1))

        // A mask sampled by the child invalidates both the child and its parent.
        frame.instances[3] = RenderInstance(rect: inner, fill: green, params: SIMD4(0, KIND_GLYPH, 0, 1))
        let mask = try renderer.renderOffscreen(frame)
        #expect(renderer.layerStats().extraPasses == 2)
        checkPixel(mask, x: 12, y: 8, color: SIMD4(0, 0.4, 0.4, 1))
        frame.glyphs.texels = Array(repeating: 0, count: 72)
        let replaced = try renderer.renderOffscreen(frame)
        #expect(renderer.layerStats().extraPasses == 2)
        checkPixel(replaced, x: 12, y: 8, color: SIMD4(0, 0, 0.8, 1))
    }

    @Test @MainActor func equalImageRectWithReplacedTexelsInvalidatesOnlyItsLayer() throws {
        let renderer = try OffscreenGPURenderer()
        let sample = RenderInstance(rect: SIMD4(6, 5, 4, 4), fill: SIMD4(0, 0, 0, 1),
                                    params: SIMD4(0, KIND_IMAGE, 0, 1), uv: SIMD4(0, 0, 2, 2))
        var frame = RenderFrame(width: 32, height: 16, srgbBlend: true, clearColor: SIMD4(0, 0, 0, 1),
                                instances: [
                                    .beginLayer(bounds: outer, clip: NO_CLIP, spec: LayerSpec(opacity: 0.5)),
                                    sample, .endLayer(),
                                ])
        frame.images = RGBA8Atlas(width: 2, height: 2, texels: Array(repeating: [0, 0, 255, 255], count: 4).flatMap { $0 })
        let cold = try renderer.renderOffscreen(frame)
        #expect(renderer.layerStats().extraPasses == 1)
        checkPixel(cold, x: 7, y: 6, color: SIMD4(0, 0, 0.5, 1))
        frame.instances[0].fill.w = 0.75
        let reused = try renderer.renderOffscreen(frame)
        #expect(renderer.layerStats().extraPasses == 0)
        checkPixel(reused, x: 7, y: 6, color: SIMD4(0, 0, 0.75, 1))
        frame.images.texels = Array(repeating: [0, 255, 0, 255], count: 4).flatMap { $0 }
        let replaced = try renderer.renderOffscreen(frame)
        #expect(renderer.layerStats().extraPasses == 1)
        checkPixel(replaced, x: 7, y: 6, color: SIMD4(0, 0.75, 0, 1))
    }

    @Test @MainActor func cachedRichEditorAndIsolatedSpansMatchDirectPaintAfterPanAndReplacement() throws {
        struct Content {
            var heading = TextEdit.fromHTML("<h2>Samples</h2><hr><p>Buffered</p>")
            var changed = false
        }
        let pan = Live<Vec2>(.zero)
        func runtime(cached: Bool) -> Runtime<Content> {
            let rt = Runtime(state: Content(), viewport: Vec2(240, 152), pixelScale: 1.25) { s, _ in
                let swatch = RGBA8Atlas(width: 1, height: 1, texels: s.changed
                    ? [40, 215, 169, 216] : [223, 126, 53, 255])
                let editor = textInput(key: "field", \Content.heading)
                    .size(129, 74).font(TextStyle(size: 14)).label("Items").color(.white)
                let details: El<Content> = text("H2O  ß code\nSamples rendered")
                    .font(TextStyle(size: 13)).wrap().byLine().size(182, 36)
                    .textCase(.uppercase).isolate(8..<12, .ltr).spanFamily(8..<12, "IBM Plex Mono")
                    .spanBaselineOffset(1..<2, -2).color(.white)
                let card: El<Content> = col().size(206, 132).p(9).gap(4).rounded(12)
                    .bg(Color(r: 0.08, g: 0.12, b: 0.19))
                    .child(row().size(188, 74).gap(10).child(image(swatch).size(48, 48)).child(editor))
                    .child(details)
                return col().sizeFull().bg(.black).p(7)
                    .child(el().size(206, 132).liveOffset(pan).child(cached ? card.cache() : card))
            }
            rt.srgbBlend = false
            return rt
        }

        let direct = runtime(cached: false), cached = runtime(cached: true)
        let reference = try OffscreenGPURenderer(), renderer = try OffscreenGPURenderer()
        for (step, expectedPasses) in [1, 0, 0, 1, 0].enumerated() {
            let time = Double(step) / 60
            if step == 2 { pan.set(Vec2(4, 4)) } // Five physical pixels on each axis.
            if step == 3 {
                for runtime in [direct, cached] {
                    runtime.update(at: time) { state, tx in
                        state.heading = TextEdit.fromHTML("<h2>Samples</h2><hr><p>Rerouted</p>")
                        state.changed = true
                        tx.instant()
                    }
                }
            }
            let expected = try reference.renderOffscreen(reference.frame(direct, at: time))
            let result = try renderer.renderOffscreen(renderer.frame(cached, at: time))
            #expect(maximumDifference(result, expected) <= 1, "frame \(step)")
            #expect(renderer.layerStats().targets == 1)
            #expect(Int(renderer.layerStats().extraPasses) == expectedPasses, "frame \(step)")
        }
    }

    @Test @MainActor func translatedFallbackMaterialUsesTheResidentTextureAndUpdatesGeometry() throws {
        let pan = Live<Vec2>(.zero)
        func make(cached: Bool) -> Runtime<Void> {
            let rt = Runtime(state: (), viewport: Vec2(64, 48), pixelScale: 1) { _, _ in
                let card: El<Void> = col().size(44, 32).p(4).gap(2)
                    .child(el().size(36, 16).rounded(8).bg(Color(r: 0.2, g: 0.35, b: 0.6, a: 0.9))
                        .systemMaterial(.glass))
                    .child(el().size(24, 6).bg(.white))
                return el().size(64, 48).p(6).liveOffset(pan).child(cached ? card.cache() : card)
            }
            rt.nativeMaterials = false
            return rt
        }
        let rt = make(cached: true), baseline = make(cached: false)
        let renderer = try OffscreenGPURenderer(), cold = try OffscreenGPURenderer()
        for (i, delta) in [Vec2.zero, Vec2(4, 2), Vec2(10, 6), .zero].enumerated() {
            let time = Double(i) / 60
            pan.set(delta)
            let reference = try cold.renderOffscreen(cold.frame(baseline, at: time))
            let frame = try renderer.frame(rt, at: time)
            #expect(rt.systemMaterials().count == 1)
            let material = try #require(rt.systemMaterials().first)
            let original = try #require(baseline.systemMaterials().first)
            #expect(material.rect == original.rect)
            #expect(material.radius == original.radius)
            if i > 0 {
                #expect(frame.instances.count == 2)
                #expect(frame.instances.first?.primitiveKind == .layer)
                #expect(frame.instances.last?.primitiveKind == .layerEnd)
                #expect(frame.elidedLayers.count == 1)
            }
            let pixels = try renderer.renderOffscreen(frame)
            #expect(renderer.layerStats().targets == 1)
            #expect(renderer.layerStats().extraPasses == (i == 0 ? 1 : 0))
            #expect(renderer.layerStats().allocations == 1)
            #expect(maximumDifference(pixels, reference) <= 1)
        }
    }

    @Test @MainActor func settledScaleUsesFourByteSDRBuckets() throws {
        let renderer = try OffscreenGPURenderer()
        try renderer.setLayerPrecision(.matchSurface)
        let scale = Live<Float>(1)
        let rt = Runtime(state: (), viewport: Vec2(200, 200), pixelScale: 1) { _, _ in
            el().size(200, 200).p(60).liveScale(scale.binding).child(
                el().size(48, 48).cache().bg(Color(r: 0.2, g: 0.5, b: 0.9))
                    .child(el().size(24, 24).bg(.white))
            )
        }
        rt.clearColor = .transparent
        rt.srgbBlend = false
        func step(_ time: Double, _ size: Int, _ passes: Int) throws {
            let frame = try renderer.frame(rt, at: time)
            _ = try renderer.renderOffscreen(frame)
            #expect(Int(renderer.layerStats().extraPasses) == passes)
            #if canImport(Metal)
            let side = (size + 63) / 64 * 64
            #else
            // GL retains a tightly fitted cache tile, with one guard texel
            // per edge, separately from its bucketed transient layer pool.
            let side = size + 2
            #endif
            #expect(Int(renderer.layerStats().bytes) == side * side * 4)
        }
        try step(0, 48, 1)
        scale.set(2)
        try step(0.016, 48, 0)
        try step(0.166, 96, 1)
        try step(0.182, 96, 0)
    }

    @Test @MainActor func sixtyGrowingFadesKeepOneSDRBucket() throws {
        let renderer = try OffscreenGPURenderer()
        try renderer.setLayerPrecision(.matchSurface)
        let scale = Live<Float>(0.9), alpha = Live<Float>(0.1)
        let rt = Runtime(state: (), viewport: Vec2(256, 256), pixelScale: 1) { _, _ in
            el().size(256, 256).child(
                el().size(180, 180).liveScale(scale.binding).liveOpacity(alpha.binding)
                    .child(el().size(180, 180).bg(.white))
                    .child(el().size(90, 90).bg(.white))
            )
        }
        rt.clearColor = .transparent
        rt.srgbBlend = false
        var first: Float = 0
        for step in 0...60 {
            let t = Float(step) / 60
            let opacity = 0.1 + 0.8 * t
            scale.set(0.9 + 0.1 * t)
            alpha.set(opacity)
            let frame = try renderer.frame(rt, at: Double(step) / 60)
            let layer = try #require(frame.instances.first { $0.primitiveKind == .layer })
            if step == 0 { first = layer.rect.z }
            if step == 60 { #expect(layer.rect.z > first) }
            let pixels = try renderer.renderOffscreen(frame)
            // Frame exposes straight sRGB. Reconstruct the offscreen
            // premultiplied texel for the raw layer comparison.
            let stored = pixels.pixel(x: 90, y: 90)
            let expected = Int((RefShader.linearToSRGB(opacity) * 255).rounded())
            for channel in 0..<3 {
                let linear = RefShader.srgbToLinear(Float(stored[channel]) / 255)
                let encoded = RefShader.linearToSRGB(linear * Float(stored.w) / 255)
                #expect(abs(Int((encoded * 255).rounded()) - expected) <= 1)
            }
            #expect(abs(Int(stored.w) - Int((opacity * 255).rounded())) <= 1)
            #expect(renderer.layerStats().allocations == 1)
            // The second row protrudes below the 180-point card. The group
            // retains its full visible height, clipped at the viewport.
            #expect(renderer.layerStats().bytes == 192 * 256 * 4)
        }
        for size: Float in [20, 19, 20] {
            let bounds = SIMD4<Float>(4, 4, size, size)
            let frame = RenderFrame(width: 256, height: 256, srgbBlend: false, clearColor: .zero, instances: [
                .beginLayer(bounds: bounds, clip: NO_CLIP, spec: LayerSpec(opacity: 0.5)),
                RenderInstance(rect: bounds, fill: SIMD4(repeating: 1)), .endLayer(),
            ])
            _ = try renderer.renderOffscreen(frame)
            #expect(renderer.layerStats().allocations == 2)
            #expect(renderer.layerStats().bytes == 64 * 64 * 4)
        }
    }

    @Test func metalLayerSpecializationResolvesEarlyDispatchAndVertexGrowth() throws {
        let source = try RenderShaders.pinnedClassicMSL(.layer)
        #expect(source.contains("const float kind = 8.0;"))
        #expect(source.contains("if (true) {"))
        #expect(!source.contains("i.params.y > 7.5"))
        #expect(!source.contains("float kind = i.params.y;"))
    }

    private func clippedLayer(gamma: Bool) -> RenderFrame {
        let bounds = SIMD4<Float>(4, 4, 40, 24), clip = SIMD4<Float>(6, 6, 42, 26)
        var begin = RenderInstance.beginLayer(bounds: bounds, clip: clip, spec: LayerSpec(opacity: 0.65))
        begin.fade.w = packClipRadii(clip: clip, radii: SIMD4(repeating: 6))
        return RenderFrame(width: 48, height: 32, srgbBlend: gamma, clearColor: .zero, instances: [
            RenderInstance(rect: SIMD4(0, 0, 48, 32), fill: SIMD4(0.15, 0.2, 0.3, 1)),
            begin,
            RenderInstance(rect: bounds, fill: SIMD4(0.9, 0.3, 0.2, 1)),
            RenderInstance(rect: SIMD4(12, 8, 20, 12), fill: SIMD4(0.2, 0.8, 0.4, 0.7)),
            .endLayer(),
        ])
    }

    #if canImport(Metal)
    @Test @MainActor func pinnedMetalCompositeMatchesGeneralPixels() throws {
        for gamma in [false, true] {
            let renderer = try OffscreenGPURenderer()
            let frame = clippedLayer(gamma: gamma)
            let baseline = try renderer.renderOffscreen(frame)
            let before = renderer.metal.renderEngine.pinnedLayerDraws
            try renderer.compilePinnedNow(UInt32(RenderPrimitiveKind.layer.rawValue))
            let pinned = try renderer.renderOffscreen(frame)
            #expect(renderer.metal.renderEngine.pinnedLayerDraws == before + 1)
            #expect(maximumDifference(baseline, pinned) <= 1)
            #expect(pinned.pixel(x: 16, y: 12) != pinned.pixel(x: 2, y: 2))
            #expect(pinned.pixel(x: 6, y: 6) == pinned.pixel(x: 2, y: 2))
        }
    }
    #elseif canImport(CRuneOffscreenGL)
    @Test @MainActor func pinnedCompositeUsesItsOwnShaderAndMatchesGeneralPixels() throws {
        try withTestGLTarget { renderer, capture in
            try renderer.prepareFrameProgram()
            renderer.preparePinned(.layer)
            #expect(renderer.pinnedPrograms.errors.isEmpty)
            try #require(renderer.pinnedPrograms.ready.contains(.layer))
            for gamma in [false, true] {
                let frame = clippedLayer(gamma: gamma)
                func paint(_ enabled: Bool) throws -> Frame {
                    renderer.pinnedPrograms.enabled = enabled ? .layer : []
                    renderer.releaseDamageCopy()
                    return try capture(frame.width, frame.height) { try renderer.draw(frame) }
                }
                let baseline = try paint(false)
                let before = renderer.pinnedDraws(.layer)
                let pinned = try paint(true)
                #expect(renderer.pinnedDraws(.layer) == before + 1)
                #expect(maximumDifference(baseline, pinned) <= 1)
                #expect(pinned.pixel(x: 16, y: 12) != pinned.pixel(x: 2, y: 2))
                #expect(pinned.pixel(x: 6, y: 6) == pinned.pixel(x: 2, y: 2))
            }
            try renderer.reloadShaders()
            #expect(renderer.pinnedPrograms.ready.isEmpty)
            #expect(renderer.pinnedDraws(.layer) == 0)
        }
    }
    #endif
}
#endif
