// crates/rune/src/runtime/tests/{text_gradient,text_effects}.rs
import RuneMotion
import RuneRef
import Testing
@testable import Rune

@Suite("Composed text gradients, ink effects, and damage")
struct TextGradientAndEffectsTests {
    private let red = Color(r: 1, g: 0, b: 0, a: 1)
    private let blue = Color(r: 0, g: 0, b: 1, a: 1)
    private let green = Color(r: 0, g: 1, b: 0, a: 1)

    @Test @MainActor func wrappedLinesUseOneVerticalGradient() throws {
        let rt = Runtime(state: (), viewport: Vec2(160, 140), pixelScale: 1) { _, _ in
            col().p(16).child(
                text("HHHHH HHHHH").key("wrap").w(110).wrap(.wrap)
                    .font(TextStyle(size: 28, weight: 700)).textGradient(.vertical(red, blue))
            )
        }
        rt.setSrgbBlend(true)
        let frame = rt.renderFrame(at: 0)
        let images = frame.instances.filter { $0.primitiveKind == .image }
        #expect(images.count >= 10)
        let lo = try #require(images.map(\.rect.y).min())
        let hi = try #require(images.map { $0.rect.y + $0.rect.w }.max())
        #expect(hi - lo > 40)
        let mid = (lo + hi) * 0.5
        var scene = CpuBootScene(frame: frame)
        scene.clear = .zero
        var target = CpuBootTarget(width: 160, height: 140)
        _ = try CpuBoot.paint(scene, into: &target, threads: 1)
        let px = target.toRGBA8Tight()
        var top = 0, bottom = 0
        for y in 0..<140 {
            for x in 0..<160 {
                let i = (y * 160 + x) * 4
                guard px[i + 3] >= 180 else { continue }
                let diff = Int(px[i]) - Int(px[i + 2])
                if Float(y) < mid, diff > 40 { top += 1 }
                if Float(y) > mid, diff < -40 { bottom += 1 }
            }
        }
        #expect(top > 80)
        #expect(bottom > 80)
    }

    #if os(macOS) || os(Linux) || os(Windows)
    @Test @MainActor func nativeReadbackRetainsBothStopsAndTransparentSurroundings() throws {
        let renderer = try OffscreenGPURenderer()
        let rt = Runtime(state: (), viewport: Vec2(260, 90), pixelScale: 1) { _, _ in
            col().p(20).child(
                text("HHHHHH").font(TextStyle(size: 36, weight: 700)).textGradient(.horizontal(red, blue))
            )
        }
        rt.setSrgbBlend(true)
        var frame = rt.renderFrame(at: 0)
        frame.clearColor = .zero
        let images = frame.instances.filter { $0.primitiveKind == .image }
        let lo = try #require(images.map(\.rect.x).min())
        let hi = try #require(images.map { $0.rect.x + $0.rect.z }.max())
        let rendered = try renderer.renderOffscreen(frame)
        let pixels = rendered.rgba
        var left = 0, right = 0, leaked = 0
        for y in 0..<rendered.height {
            for x in 0..<rendered.width {
                let i = (y * rendered.width + x) * 4
                let r = pixels[i], g = pixels[i + 1], b = pixels[i + 2], a = pixels[i + 3]
                if (x < 10 || y < 10) && a > 0 { leaked += 1 }
                guard a > 180, g < 40 else { continue }
                if Float(x) < lo + (hi - lo) * 0.25, r > 150, b < 100 { left += 1 }
                if Float(x) > lo + (hi - lo) * 0.75, b > 150, r < 100 { right += 1 }
            }
        }
        #expect(leaked == 0)
        #expect(left > 40)
        #expect(right > 40)
    }
    #endif

    @Test @MainActor func spanInkPaintsAboveEffectsAndOverridesOnlyItsGradientGlyph() throws {
        let rt = Runtime(state: (), viewport: Vec2(200, 140), pixelScale: 1) { _, _ in
            col().p(30).child(
                rich("AB", [RichSpan(1..<2).color(.white)]).key("combo")
                    .font(TextStyle(size: 36, weight: 700)).opacity(0.6)
                    .textGradient(.horizontal(red, blue)).textStroke(3, green).textShadow(8, 6, 0, .white)
            )
        }
        rt.setPaintKeepStrict(true)
        let draws = rt.renderFrame(at: 0).instances
        #expect(draws.filter { $0.primitiveKind == .glyph }.count == 5)
        #expect(draws.filter { $0.primitiveKind == .image }.count == 1)
        let stroke = try #require(draws.lastIndex {
            $0.primitiveKind == .glyph && $0.fill.y > 0.4 && $0.fill.x < 0.05 && $0.fill.z < 0.05
        })
        let gradient = try #require(draws.firstIndex { $0.primitiveKind == .image })
        #expect(gradient > stroke)
        #expect(draws[gradient].fill.w > 0)
        _ = rt.renderFrame(at: 1.0 / 60)
        #expect(!rt.isAnimating)
        #expect(rt.paintKeepMismatches == 0)
    }

    @Test func referencePaintSharesEffectsAndKeepsSpanColor() throws {
        let rt = Runtime(state: (), viewport: Vec2(200, 140), pixelScale: 1) { _, _ in
            col().p(30).child(
                rich("AB", [RichSpan(1..<2).color(.white)])
                    .font(TextStyle(size: 36, weight: 700))
                    .textGradient(.horizontal(red, blue)).textStroke(3, green).textShadow(8, 6, 0, .white)
            )
        }
        let draws = rt.frame(at: 0).primitives
        let glyphs = draws.filter { $0.kind == .glyph }
        #expect(glyphs.count == 5)
        #expect(draws.filter { $0.kind == .image }.count == 1)
        let gradient = try #require(draws.firstIndex { $0.kind == .image })
        let stroke = try #require(draws.lastIndex { $0.kind == .glyph && $0.fill.y > 0.95 && $0.fill.x < 0.1 })
        #expect(stroke < gradient)
        #expect(glyphs.last?.fill == Color.white.simd4(srgb: rt.srgbBlend))
        #expect(draws[gradient].uv.z <= 1 && draws[gradient].uv.w <= 1)
        let placed = rt.textFx.effectsRasterized
        #expect(placed == 4)
        _ = rt.frame(at: 1)
        #expect(rt.textFx.effectsRasterized == placed)
    }

    @Test func aMagnifiedMaskKeepsItsGradientEndpoints() throws {
        let ordinary = try #require(TextGradientSampler(.horizontal(red, blue), box: SIMD4(0, 0, 12, 4), srgb: true))
        let magnified = try #require(TextGradientSampler(.horizontal(red, blue), box: SIMD4(0, 0, 24, 8), srgb: true))
        let mask = [UInt8](repeating: 255, count: 48)
        let expected = ordinary.shadeGlyphRGBA(mask, width: 12, height: 4, relX: 0, relY: 0, gamma: 1)
        let actual = magnified.shadeGlyphRGBA(mask, width: 12, height: 4, relX: 0, relY: 0, gamma: 1,
                                              pixelStep: SIMD2(2, 2))
        #expect(expected == actual)
        #expect(actual[0] > 230 && actual[46] > 230)
    }

    @Test func paragraphMaskRowsIncludeShadowsFromDistantLines() throws {
        func make() -> Runtime<Void> {
            Runtime(state: (), viewport: Vec2(200, 80), pixelScale: 1) { _, _ in
                col().child(
                    text("H\nH").byLine().offset(20, -150).font(TextStyle(size: 20, weight: 700))
                        .textShadow(0, 158, 4, blue)
                )
            }
        }
        let reference = make().frame(at: 0)
        let native = make().renderFrame(at: 0)
        let refShadows = reference.primitives.filter { $0.kind == .glyph && $0.fill.z > 0.95 && $0.fill.x < 0.1 }
        let masks = native.instances.filter { $0.primitiveKind == .glyph && $0.fill.z > 0.95 && $0.fill.x < 0.1 }
        #expect(refShadows.count == 2)
        #expect(masks.count == 2)
    }

    @Test func referencePaintIncludesShadowsFromAboveTheViewport() throws {
        let rt = Runtime(state: (), viewport: Vec2(200, 80), pixelScale: 1) { _, _ in
            col().child(
                text("H").offset(20, -42).font(TextStyle(size: 28, weight: 700))
                    .textShadow(0, 54, 4, blue)
            )
        }
        let masks = rt.frame(at: 0).primitives.filter { $0.kind == .glyph }
        let shadow = try #require(masks.first { $0.fill.z > 0.95 && $0.fill.x < 0.1 })
        #expect(shadow.rect.y + shadow.rect.w > 0)
        #expect(shadow.rect.y < 80)
    }

    @Test func largeGradientScratchRestsWithoutDroppingLiveGlyphs() throws {
        let rt = Runtime(state: (), viewport: Vec2(400, 240), pixelScale: 1) { _, _ in
            col().p(10).child(
                text("M").font(TextStyle(size: 144, weight: 700))
                    .textGradient(.horizontal(red, blue))
            )
        }
        let cache = rt.textFx.gradientGlyphs
        let first = rt.frame(at: 0)
        #expect(first.primitives.contains { $0.kind == .image })
        #expect(cache.scratchCapacity > 1024)
        let bytes = cache.bytes
        #expect(bytes > 4096)
        rt.trimCompanionScratch(idleRest: true)
        #expect(cache.scratchCapacity <= 1024)
        #expect(cache.bytes == bytes)
        _ = rt.frame(at: 1)
        #expect(cache.scratchCapacity <= 1024)
        #expect(cache.bytes == bytes)
        rt.dropHiddenMasks()
        #expect(cache.count == 0)
        #expect(cache.bytes == 0)
    }

    @Test @MainActor func strokeAndShadowIncreaseDamage() throws {
        let rt = Runtime(state: false, viewport: Vec2(240, 160), pixelScale: 1) { enabled, _ in
            let label: El<Bool> = text("Hi").key("label").font(TextStyle(size: 28, weight: 600)).color(.white)
            return col().p(40).child(enabled ? label.textStroke(6, red).textShadow(24, 18, 8, blue) : label)
        }
        rt.setPaintKeepStrict(true)
        var damage = FrameDamage()
        func plan(_ frame: RenderFrame) -> FrameDamagePlan {
            let atlas = FrameDamageGlyphAtlas(resets: rt.textSystem.glyphAtlas.resets, rasterized: frame.glyphRasterized)
            return damage.plan(instances: frame.instances, size: (240, 160),
                               clear: SIMD4(0, 0, 0, 1), swap: 1, atlas: atlas,
                               fadeStops: frame.fadeStops, forceWholeFrames: false)
        }
        let first = rt.renderFrame(at: 0)
        let plain = first.instances.filter { $0.primitiveKind == .glyph }
        _ = plan(first)
        let right = try #require(plain.map { $0.rect.x + $0.rect.z }.max())
        let bottom = try #require(plain.map { $0.rect.y + $0.rect.w }.max())
        rt.update { enabled, tx in enabled = true; tx.instant() }
        let changed = rt.renderFrame(at: 1.0 / 60)
        let result = plan(changed)
        guard case let .part(rects, _) = result else {
            Issue.record("Expected partial damage for an expanded glyph effect, got \(result)")
            return
        }
        let dirtyRight = try #require(rects.map { Float($0.x + $0.z) }.max())
        let dirtyBottom = try #require(rects.map { Float($0.y + $0.w) }.max())
        #expect(dirtyRight >= right + 24)
        #expect(dirtyBottom >= bottom + 18)
        _ = rt.renderFrame(at: 2.0 / 60)
        #expect(!rt.isAnimating)
        #expect(rt.paintKeepMismatches == 0)
    }

    @Test func plainNeighborRetainsMasksAcrossNewTextCommits() throws {
        let rt = Runtime(state: 0, viewport: Vec2(200, 100), pixelScale: 1) { tick, _ in
            col().p(20)
                .child(text("Hello world").key("plain").font(TextStyle(size: 16, weight: 400)).color(.white))
                .child(text("tick \(tick)").key("tick"))
        }
        rt.textSystem.smoothing = .off
        _ = rt.renderFrame(at: 0)
        _ = rt.renderFrame(at: 1.0 / 60)
        let id = try #require(rt.flatNodes.first { $0.key == "plain" }?.nodeId)
        let old = try #require(rt.labelDraws[id])
        rt.update { n, _ in n += 1 }
        _ = rt.renderFrame(at: 2.0 / 60)
        let next = try #require(rt.labelDraws[id])
        let same = old.draws.withUnsafeBufferPointer { a in
            next.draws.withUnsafeBufferPointer { b in a.baseAddress == b.baseAddress }
        }
        #expect(same)
    }
}
