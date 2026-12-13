import Testing
@testable import Rune

@Suite("Damage hidden by an unchanged opaque surface")
struct FrameDamageOcclusionTests {
    private typealias Rect = SIMD4<UInt32>
    private let size: (UInt32, UInt32) = (1220, 2712)
    private let clear = SIMD4<Float>(0, 0, 0, 1)
    private let sheet = RenderInstance(rect: SIMD4(0, 760, 1220, 1952), radii: SIMD4(28.8, 28.8, 0, 0),
                                       fill: SIMD4(0.12, 0.13, 0.16, 1), params: SIMD4(0, KIND_RECT, 0, 1))
    private let interior = Rect(48, 824, 1172, 2680)

    private func rect(_ position: SIMD4<Float>, _ fill: SIMD4<Float>) -> RenderInstance {
        RenderInstance(rect: position, fill: fill, params: SIMD4(0, KIND_RECT, 0, 1))
    }

    private func glyph(_ x: Float, _ y: Float, _ tag: Float) -> RenderInstance {
        RenderInstance(rect: SIMD4(x, y, 8, 12), fill: SIMD4(tag, 0.9, 0.9, 1), params: SIMD4(0, KIND_GLYPH, 0, 1))
    }

    private func scene(_ dy: Float, _ tileCount: Int, _ card: RenderInstance, _ glyphCount: Int) -> [RenderInstance] {
        var result: [RenderInstance] = []
        for i in 0..<tileCount {
            let x = 16 + Float(i % 2) * 600
            let y = (Float(i / 2) * 340 + dy).truncatingRemainder(dividingBy: 2712)
            result.append(RenderInstance(rect: SIMD4(x, y, 588, 320), fill: clear, params: SIMD4(0, KIND_IMAGE, 1, 1),
                                          uv: SIMD4(Float(i), 0, 64, 64)))
        }
        result.append(rect(SIMD4(0, 0, 1220, 2712), SIMD4(0, 0, 0, 0.45)))
        result.append(card)
        for g in 0..<glyphCount {
            result.append(glyph(card.rect.x + 48 + Float(g % 32) * 24,
                                card.rect.y + 64 + Float(g / 32) * 28, Float(g)))
        }
        return result
    }

    private func plan(_ old: [RenderInstance], _ new: [RenderInstance],
                      atlas: FrameDamageGlyphAtlas = FrameDamageGlyphAtlas()) -> FrameDamagePlan {
        var damage = FrameDamage()
        let first = damage.plan(instances: old, size: size, clear: clear, swap: 1, forceWholeFrames: false)
        if case .part = first { Issue.record("The initial frame must always be complete") }
        return damage.plan(instances: new, size: size, clear: clear, swap: 1, atlas: atlas, forceWholeFrames: false)
    }

    private func excludes(_ inside: Rect, in plan: FrameDamagePlan, measure: Bool = false) {
        guard case let .part(draw, present) = plan else {
            Issue.record("Expected partial damage, got \(plan)")
            return
        }
        #expect(!draw.isEmpty && draw.count <= FrameDamage.maxRects)
        #expect(present.count == draw.count)
        var total: UInt64 = 0
        for (scissor, signedEdges) in zip(draw, present) {
            let edges = Rect(clamping: signedEdges)
            #expect(edges == Rect(scissor.x, scissor.y, scissor.x + scissor.z, scissor.y + scissor.w))
            let overlap = edges.x < inside.z && inside.x < edges.z && edges.y < inside.w && inside.y < edges.w
            #expect(!overlap, "Damage \(edges) overlapped opaque interior \(inside)")
            total += UInt64(scissor.z) * UInt64(scissor.w)
        }
        if measure { #expect(total * 100 < UInt64(size.0) * UInt64(size.1) * 35) }
    }

    @discardableResult
    private func compare(_ old: [RenderInstance], _ new: [RenderInstance], sparse: Bool = false) -> FrameDamageArea {
        var fast = FrameDamageScratch()
        var general = FrameDamageScratch()
        let actual = FrameDamage.changed(oldFull: old, newFull: new, size: size, scratch: &fast)
        let reference = FrameDamage.changedWithOcclusion(old: old, new: new, size: size, scratch: &general,
                                                         allowOcclusion: true, allowFast: false)
        #expect(actual == reference.area)
        if sparse { #expect(fast.counts.capacity == 0) }
        return actual
    }

    @Test func scrollingBehindRoundedSheetAndCenteredCard() {
        let old = scene(0, 16, sheet, 320)
        let new = scene(48, 16, sheet, 320)
        compare(old, new, sparse: true)
        excludes(interior, in: plan(old, new), measure: true)

        var card = rect(SIMD4(154, 360, 912, 2000), SIMD4(0.14, 0.15, 0.18, 1))
        card.radii = SIMD4(repeating: 28.8)
        excludes(Rect(160, 400, 1060, 2320), in: plan(scene(0, 16, card, 320), scene(48, 16, card, 320)))
    }

    @Test func remountedAndReorderedBackgroundStillExcludesSheet() {
        excludes(interior, in: plan(scene(0, 20, sheet, 200), scene(80, FrameDamage.manyLimit + 40, sheet, 200)))
        var old = scene(0, 16, sheet, 64)
        var new = old
        new[..<16].reverse()
        excludes(interior, in: plan(old, new))
        old.append(glyph(500, 1500, 1))
        new.append(glyph(500, 1500, 2))
        if case .part = plan(old, new) { Issue.record("A mutated suffix cannot occlude a reordered background") }
    }

    @Test func completeOcclusionSurvivesNewlyRasterizedGlyphs() {
        let modal = rect(SIMD4(-2, -2, 1224, 2716), SIMD4(0.1, 0.1, 0.12, 1))
        let atlas = FrameDamageGlyphAtlas(rasterized: 1, dirtyRows: true)
        let old = scene(0, 16, modal, 320)
        let new = scene(48, 16, modal, 320)
        let result = plan(old, new, atlas: atlas)
        #expect(result == .part(draw: [Rect(0, 0, 1, 1)], present: [SIMD4(0, 0, 1, 1)]))
        var scratch = FrameDamageScratch()
        let raw = FrameDamage.changedWithOcclusion(old: old, new: new, size: size, scratch: &scratch,
                                                    allowOcclusion: true)
        #expect(!raw.rawUnchanged && raw.area == .rects([]))
    }

    @Test func invalidOccludersAndInPlaceAtlasWritesRequireFullFrames() {
        var translucent = sheet
        translucent.fill.w = 0.92
        let old = scene(0, 16, sheet, 16)
        let new = scene(48, 16, sheet, 16)
        let layer = RenderInstance.beginLayer(bounds: SIMD4(0, 0, 1220, 2712), clip: NO_CLIP, spec: LayerSpec(opacity: 0.9))
        let blur = RenderInstance(rect: SIMD4(100, 800, 400, 200), params: SIMD4(12, KIND_BACKDROP_BLUR, 0, 1))
        let effect = RenderInstance(rect: blur.rect, params: SIMD4(0, KIND_EFFECT, 0, 1))
        let invalid = [
            plan(scene(0, 16, translucent, 16), scene(48, 16, translucent, 16)),
            plan(old + [blur], new + [blur]),
            plan(old + [effect], new + [effect]),
            plan([layer] + old + [.endLayer()], [layer] + new + [.endLayer()]),
            plan(old, new, atlas: FrameDamageGlyphAtlas(dirtyRows: true))
        ]
        for result in invalid {
            if case .part = result { Issue.record("Unsafe suffix subtraction produced \(result)") }
        }
    }

    @Test func backdropAndNonLocalLayersBeforeTheSuffixKeepHiddenChanges() {
        let blur = RenderInstance(rect: SIMD4(180, 660, 240, 120), params: SIMD4(20, KIND_BACKDROP_BLUR, 0, 1))
        let bounds = SIMD4<Float>(180, 720, 260, 200)
        let blurredLayer = RenderInstance.beginLayer(bounds: bounds, clip: NO_CLIP, spec: LayerSpec(blur: 24))
        let rotated = RenderInstance.beginLayer(bounds: bounds, clip: NO_CLIP).turned(angle: 0.6, pivot: SIMD2(310, 820))
        let tail = glyph(100, 1000, 1)
        func build(_ fill: SIMD4<Float>) -> [[RenderInstance]] {
            let middle = [rect(SIMD4(220, 810, 160, 80), fill), RenderInstance.endLayer(),
                          rect(SIMD4(700, 950, 80, 80), fill), sheet, tail]
            return [
                [rect(SIMD4(200, 800, 200, 100), fill), blur, rect(SIMD4(600, 900, 100, 100), fill), sheet, tail],
                [rect(SIMD4(100, 900, 80, 80), fill), blurredLayer] + middle,
                [rotated] + middle
            ]
        }
        let expected = [Rect(200, 800, 400, 900), Rect(220, 810, 380, 890), Rect(220, 810, 380, 890)]
        for (i, pair) in zip(build(SIMD4(0.2, 0.4, 0.6, 1)), build(SIMD4(0.9, 0.3, 0.2, 1))).enumerated() {
            let actual = compare(pair.0, pair.1)
            guard case let .rects(rects) = actual else {
                Issue.record("Local changes around the effect should be bounded")
                continue
            }
            let r = expected[i]
            #expect(rects.contains { $0.x <= r.x && $0.y <= r.y && $0.z >= r.z && $0.w >= r.w })
        }
    }
}
