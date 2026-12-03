import Foundation
import Testing
@testable import Rune

// Upstream 49a215ed3: rune-text `raster/effects_tests.rs` and rune `runtime/tests/text_effects.rs`.

private let red = Color(r: 1, g: 0, b: 0, a: 1)
private let blue = Color(r: 0, g: 0, b: 1, a: 1)

private func cpuChannelOrder() throws -> (r: Int, g: Int, b: Int) {
    let scene = CpuBootScene(instances: [RenderInstance(rect: SIMD4(0, 0, 2, 2), fill: SIMD4(1, 0, 0, 1),
                                                        params: SIMD4(0, KIND_RECT, 0, 1), clip: NO_CLIP)],
                             size: (2, 2))
    var t = CpuBootTarget(width: 2, height: 2)
    _ = try CpuBoot.paint(scene, into: &t, threads: 1)
    return Array(t.pixels[0..<4]).firstIndex(of: 255) == 2 ? (2, 1, 0) : (0, 1, 2)
}

@MainActor
private func renderCPU(_ frame: RenderFrame, w: Int, h: Int) throws -> [UInt8] {
    var scene = CpuBootScene(frame: frame)
    scene.clear = SIMD4(0, 0, 0, 1)
    var target = CpuBootTarget(width: w, height: h)
    _ = try CpuBoot.paint(scene, into: &target, threads: 1)
    return target.pixels
}

@Suite("Sync3355 graphics: glyph effect masks (effects_tests.rs)")
struct Sync3355GraphicsTextEffectsRasterTests {
    @Test("blurAlpha expands bounds and preserves mass")
    func blurAlphaExpandsBoundsAndPreservesMass() throws {
        let src = [UInt8](repeating: 255, count: 16)
        let out = try #require(GlyphEffects.blurAlpha(src, width: 4, height: 4, sigma: 2))
        #expect(out.radius == 6)
        #expect(out.width == 16 && out.height == 16)
        #expect(out.data.count == out.width * out.height)
        let center = out.data[8 * out.width + 8]
        let ring = out.data[2 * out.width + 8]
        #expect(center > 100, "blurred centre should remain bright, got \(center)")
        #expect(ring > 0 && ring < center, "blurred halo should taper off smoothly, got ring=\(ring), center=\(center)")
        let srcSum = src.reduce(0.0) { $0 + Double($1) }
        let dstSum = out.data.reduce(0.0) { $0 + Double($1) }
        #expect(abs(dstSum - srcSum) < srcSum * 0.05, "blur mass drifted: src=\(srcSum) dst=\(dstSum)")
    }

    @Test("stroked mask expands bounds on every side and keeps the fill covered")
    func strokedMaskExpandsBounds() throws {
        // A 6 × 10 "glyph" with anti-aliased left/right edges.
        let (w, h) = (6, 10)
        var src = [UInt8](repeating: 255, count: w * h)
        for y in 0..<h { src[y * w] = 128; src[y * w + w - 1] = 128 }
        let stroke = try #require(GlyphEffects.mask(.stroke(widthPx: 3), source: src, width: w, height: h))
        #expect(stroke.padLeft == 4 && stroke.padTop == 4)
        #expect(stroke.width == w + 8 && stroke.height == h + 8)
        // The source interior and a ring 2 px outside it are fully covered; 5 px out is empty.
        #expect(stroke.data[(4 + 5) * stroke.width + 4 + 3] == 255)
        #expect(stroke.data[(4 + 5) * stroke.width + 4 - 2] == 255)
        #expect(stroke.data[(4 - 2) * stroke.width + 4 + 3] == 255)
        #expect(stroke.data[0] == 0)
        let lit = stroke.data.filter { $0 > 0 }.count
        #expect(lit > w * h + 40, "stroke mask must extend past the fill (lit=\(lit))")
        // Radius zero reproduces the source coverage.
        let same = try #require(GlyphEffects.dilate(src, width: w, height: h, radius: 0))
        #expect(same.pad == 1)
        #expect(same.data[(1 + 3) * same.width + 1] == 128)
        #expect(same.data[(1 + 3) * same.width + 3] == 255)
        #expect(same.data[0] == 0)
    }

    @Test("blurred shadow mask expands beyond the hard shadow")
    func blurredShadowExpandsBeyondHard() throws {
        let src = [UInt8](repeating: 255, count: 12 * 16)
        let hard = try #require(GlyphEffects.mask(.shadow(strokePx: 0, blurPx: 0), source: src, width: 12, height: 16))
        let soft = try #require(GlyphEffects.mask(.shadow(strokePx: 0, blurPx: 8), source: src, width: 12, height: 16))
        #expect(hard.width == 12 && hard.height == 16 && hard.padLeft == 0)
        #expect(soft.width > hard.width + 10)
        #expect(soft.height > hard.height + 10)
        #expect(GlyphEffect.shadow(strokePx: 0, blurPx: 8).isSoftBlur)
        let strokeBits = GlyphEffect.stroke(widthPx: 3).keyBits
        #expect(strokeBits.0 == GlyphEffect.strokeKey && strokeBits.1 == UInt32(48) << 16)
        let shadowBits = GlyphEffect.shadow(strokePx: 1, blurPx: 2).keyBits
        #expect(shadowBits.0 == GlyphEffect.shadowKey && shadowBits.1 == (UInt32(16) << 16) | 32)
        #expect(GlyphEffect.quantizePx(.nan) == 0 && GlyphEffect.quantizePx(0.001) == 1)
    }

    @Test("a repeated stroke hits the effect mask cache")
    @MainActor
    func strokeCachesInAtlas() {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(120, 80), pixelScale: 1) { tick, _ in
            col().p(20).child(text("H").font(TextStyle(size: 24, weight: 600)).color(.white).textStroke(3, red))
                .child(text("t\(tick)"))
        }
        _ = rt.renderFrame(at: 0)
        let first = rt.textFx.effectsRasterized
        #expect(first == 1, "first stroke rasterizes once")
        rt.update { tick, _ in tick += 1 }
        _ = rt.renderFrame(at: 1.0 / 60.0)
        #expect(rt.textFx.effectsRasterized == first, "repeated stroke must hit the effect cache")
    }
}

@Suite("Sync3355 graphics: El.textStroke / El.textShadow runtime (text_effects.rs)")
struct Sync3355GraphicsTextEffectsRuntimeTests {
    @Test("builders clamp and keep plain text state empty")
    func buildersClampAndKeepPlainEmpty() {
        let plain: El<Void> = text("plain")
        #expect(plain.runtimeExtraCount == 0)
        #expect(!plain.hasGlyphEffects)
        #expect(plain.textEffectBleedPt == 0)

        let noop: El<Void> = text("noop")
            .textStroke(0, red).textStroke(-2, red).textStroke(.nan, red).textStroke(.infinity, red)
            .textStroke(2, .transparent)
            .textShadow(2, 2, 4, .transparent).textShadow(.nan, 2, 0, .black)
            .textShadow(2, .infinity, 0, .black).textShadow(2, 2, .nan, .black)
        #expect(noop.runtimeExtraCount == 0)
        #expect(!noop.hasGlyphEffects)

        var styled: El<Void> = text("title")
            .textStroke(40, red)
            .textShadow(4, -3, 99, .black)
            .textShadows([TextShadow(1, 2, -5, .white)])
        #expect(styled.textStrokeSpec?.width == 16)
        #expect(styled.textShadowSpecs.count == 2)
        #expect(styled.textShadowSpecs.first?.blur == 32)
        #expect(styled.textShadowSpecs.last?.blur == 0)
        #expect(styled.hasGlyphEffects)
        #expect(styled.textEffectBleedPt > 16)

        styled.setTextStroke(0, red)
        #expect(styled.textStrokeSpec == nil)
        styled.clearTextShadows()
        #expect(styled.textShadowSpecs.isEmpty)
        #expect(!styled.hasGlyphEffects)

        let box: El<Void> = el().textStroke(2, red).textShadow(2, 2, 4, .black)
        #expect(box.runtimeExtraCount == 0)
    }

    @Test("emission order puts shadows before strokes before fills")
    @MainActor
    func emissionOrder() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(240, 140), pixelScale: 1) { _, _ in
            col().p(40).child(
                text("AB").key("t").font(TextStyle(size: 28, weight: 700)).color(.white)
                    .textStroke(3, red).textShadow(8, 6, 0, blue)
            )
        }
        rt.setSrgbBlend(true)
        let frame = rt.renderFrame(at: 0)
        let glyphs = frame.instances.filter { $0.params.y == KIND_GLYPH }
        try #require(glyphs.count == 6, "expected 2 shadow + 2 stroke + 2 fill glyph instances, got \(glyphs.count)")
        for g in glyphs[0..<2] {
            #expect(g.fill.z > 0.9 && g.fill.x < 0.05 && g.fill.y < 0.05, "expected blue shadow, got \(g.fill)")
            #expect(g.params.w == 1, "shadow mask uses linear coverage")
        }
        for g in glyphs[2..<4] {
            #expect(g.fill.x > 0.9 && g.fill.y < 0.05 && g.fill.z < 0.05, "expected red stroke, got \(g.fill)")
            #expect(g.params.w == 1, "stroke mask uses linear coverage")
        }
        for g in glyphs[4..<6] {
            #expect(g.fill.x > 0.9 && g.fill.y > 0.9 && g.fill.z > 0.9, "expected white fill, got \(g.fill)")
        }
        #expect(abs(glyphs[0].rect.x - glyphs[2].rect.x - 8) <= 1.5)
        #expect(abs(glyphs[0].rect.y - glyphs[2].rect.y - 6) <= 1.5)
        #expect(glyphs[2].rect.x < glyphs[4].rect.x)
        #expect(glyphs[2].rect.y < glyphs[4].rect.y)
        #expect(glyphs[2].rect.x + glyphs[2].rect.z > glyphs[4].rect.x + glyphs[4].rect.z)
        #expect(glyphs[2].rect.y + glyphs[2].rect.w > glyphs[4].rect.y + glyphs[4].rect.w)
    }

    @Test("CPU boot renders a crisp stroke, a hard shadow, and a blurred shadow")
    @MainActor
    func cpuBootStrokeAndShadows() throws {
        let ch = try cpuChannelOrder()
        let strokeRt = Runtime<Void>(state: (), viewport: Vec2(160, 140), pixelScale: 1) { _, _ in
            col().p(40).child(text("H").font(TextStyle(size: 36, weight: 700)).color(.white).textStroke(4, red))
        }
        strokeRt.setSrgbBlend(true)
        let px = try renderCPU(strokeRt.renderFrame(at: 0), w: 160, h: 140)
        var (redOnly, white) = (0, 0)
        for i in stride(from: 0, to: px.count, by: 4) {
            let (r, g, b) = (px[i + ch.r], px[i + ch.g], px[i + ch.b])
            if r > 180 && g < 40 && b < 40 { redOnly += 1 }
            if r > 200 && g > 200 && b > 200 { white += 1 }
        }
        #expect(redOnly > 80, "expected visible red stroke halo pixels (got \(redOnly))")
        #expect(white > 80, "expected white fill pixels drawn over stroke (got \(white))")

        func shadowPixels(blur: Float) throws -> [UInt8] {
            let rt = Runtime<Float>(state: blur, viewport: Vec2(180, 160), pixelScale: 1) { blur, _ in
                col().p(40).child(text("H").font(TextStyle(size: 36, weight: 700)).color(.white).textShadow(14, 12, blur, blue))
            }
            rt.setSrgbBlend(true)
            return try renderCPU(rt.renderFrame(at: 0), w: 180, h: 160)
        }
        func countBlue(_ buf: [UInt8]) -> (total: Int, mid: Int) {
            var (total, mid) = (0, 0)
            for i in stride(from: 0, to: buf.count, by: 4) {
                let (r, g, b) = (buf[i + ch.r], buf[i + ch.g], buf[i + ch.b])
                if b > 10 && r < 40 && g < 40 {
                    total += 1
                    if b < 220 { mid += 1 }
                }
            }
            return (total, mid)
        }
        let hard = countBlue(try shadowPixels(blur: 0))
        let soft = countBlue(try shadowPixels(blur: 10))
        #expect(hard.total > 60, "expected hard blue shadow pixels (got \(hard.total))")
        #expect(soft.total > hard.total + 100, "blurred shadow must cover a wider footprint (soft=\(soft.total), hard=\(hard.total))")
        #expect(soft.mid > 100, "blurred shadow must produce smooth intermediate alpha falloff (mid=\(soft.mid))")
    }

    @Test("shadow of text above the viewport still paints, and CSS export carries stroke and shadow")
    @MainActor
    func shadowBleedAndCSS() throws {
        let ch = try cpuChannelOrder()
        func make() -> El<Void> {
            col().child(
                text("H").offset(20, -36).font(TextStyle(size: 28, weight: 700)).color(.white)
                    .textStroke(2, red).textShadow(0, 48, 4, blue)
            )
        }
        let rt = Runtime<Void>(state: (), viewport: Vec2(120, 80), pixelScale: 1) { _, _ in make() }
        rt.setSrgbBlend(true)
        let px = try renderCPU(rt.renderFrame(at: 0), w: 120, h: 80)
        var bluePx = 0
        for i in stride(from: 0, to: px.count, by: 4) where px[i + ch.b] > 20 && px[i + ch.r] < 40 { bluePx += 1 }
        #expect(bluePx > 30, "downward shadow of offscreen-top text must still paint inside the viewport (bluePx=\(bluePx))")

        let node: El<Void> = text("H").font(TextStyle(size: 28, weight: 700)).color(.white)
            .textStroke(2, red).textShadow(0, 48, 4, blue)
        var decls: [HTMLCSSExporter.Decl] = []
        HTMLCSSExporter.text(node, into: &decls)
        #expect(decls.contains { $0.property == "-webkit-text-stroke" && $0.value.hasPrefix("4px ") })
        #expect(decls.contains { $0.property == "paint-order" && $0.value == "stroke fill" })
        #expect(decls.contains { $0.property == "text-shadow" })
    }
}
