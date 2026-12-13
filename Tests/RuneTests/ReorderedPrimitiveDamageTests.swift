import Testing
@testable import Rune

@Suite("Reordered primitive clusters")
struct ReorderedPrimitiveDamageTests {
    let size: (UInt32, UInt32) = (1600, 1000)

    func bar(_ x: Int, _ y: Int, _ tag: Int) -> RenderInstance {
        RenderInstance(rect: SIMD4(Float(x), Float(y), 8, 20),
                       fill: SIMD4(Float(tag) / 1000, 0, 0, 1), params: SIMD4(0, KIND_RECT, 0, 1))
    }

    @Test func reorderedOpaqueMasksAndFadeStopsKeepClustersDisjoint() {
        let bounds = SIMD4<Float>(40, 40, 240, 80)
        var mask = RenderInstance.beginLayer(bounds: bounds, clip: NO_CLIP)
        mask.params.w = layerMaskParam
        var fade = mask
        fade.params.w = layerFadeStopsParam
        #expect(FrameDamage.layerInPlace(mask) && FrameDamage.layerInPlace(fade))
        var top = [mask], bottom = [fade]
        for i in 0..<20 {
            top.append(bar(50+i*10, 50, i+1))
            bottom.append(bar(1200+i*10, 900, i+40))
        }
        top.append(.endLayer())
        bottom.append(.endLayer())
        var s = FrameDamageScratch()
        let area = FrameDamage.changed(oldFull: top + bottom, newFull: bottom + top, size: size, scratch: &s)
        guard case .rects(let r) = area, r.count == 2 else {
            Issue.record("Expected two disjoint dirty regions, got \(area)")
            return
        }
        #expect(FrameDamage.intersectRect(r[0], r[1]) == nil)
        top[0].params.z = 4
        #expect(FrameDamage.changed(oldFull: top + bottom, newFull: bottom + top, size: size, scratch: &s) == .all)
    }

    @Test func insertionResyncsAcrossUnchangedLargeContent() {
        let a = bar(50, 50, 91), b = bar(66, 50, 92)
        var old = [a,b], new = [b,a,bar(82,50,93)]
        for i in 0..<42 {
            let unchanged = RenderInstance(rect: SIMD4(20, Float(100+i*18), 1560, 16), fill: .one)
            old.append(unchanged)
            new.append(unchanged)
        }
        for i in 0..<20 {
            old.append(bar(1200+i*14, 920, i+1))
            new.append(bar(1200+i*14, 920, i+50))
        }
        var s = FrameDamageScratch()
        for (before, after) in [(old,new), (new,old)] {
            let area = FrameDamage.changed(oldFull: before, newFull: after, size: size, scratch: &s)
            guard case .rects(let rects) = area else {
                Issue.record("Expected partial redraw, got \(area)")
                return
            }
            #expect(rects.count == 2)
            #expect(rects.reduce(UInt64(0)) { $0 + FrameDamage.area64($1) } < 160_000)
        }
    }
}

extension ReorderedPrimitiveDamageTests {
    @Test func disjointMaskAndBackdropCanRemainBesideAScrollingPane() {
        let viewport = SIMD4<Float>(300, 80, 1260, 700)
        let size: (UInt32, UInt32) = (1280, 720)
        let clear = SIMD4<Float>(0.06, 0.07, 0.09, 1)
        func scene(_ offset: Float, blur: SIMD4<Float>) -> [RenderInstance] {
            var drum = RenderInstance.beginLayer(bounds: SIMD4(10, 100, 180, 40), clip: SIMD4(10, 100, 190, 140))
            drum.params.w = layerMaskParam
            var result = [drum, bar(24, 110, 901), .endLayer(),
                          RenderInstance(rect: blur, params: SIMD4(4, KIND_BACKDROP_BLUR, 0, 1))]
            for row in 0..<48 {
                let y = Float(80 + row * 24) - offset
                guard y + 24 > 80 && y < 700 else { continue }
                let shade = Float(row % 5) * 0.02 + 0.12
                result.append(RenderInstance(rect: SIMD4(316, y + 2, 920, 20),
                    fill: SIMD4(shade, 0.14, 0.18, 1), params: SIMD4(0, KIND_RECT, 0, 1), clip: viewport))
                for column in 0..<6 {
                    let x = Float(324 + column * 24)
                    result.append(RenderInstance(rect: SIMD4(x, y + 5, 8, 14), fill: .one,
                        params: SIMD4(0, KIND_GLYPH, 0, 1), uv: SIMD4(Float(row * 16 + column), 0, 8, 14),
                        clip: viewport))
                }
            }
            return result
        }
        func plan(blur: SIMD4<Float>) -> FrameDamagePlan {
            var damage = FrameDamage()
            _ = damage.plan(instances: scene(0, blur: blur), size: size, clear: clear, swap: 1,
                            forceWholeFrames: false, allowScroll: true)
            return damage.plan(instances: scene(24, blur: blur), size: size, clear: clear, swap: 1,
                               forceWholeFrames: false, allowScroll: true)
        }
        let separated = plan(blur: SIMD4(10, 10, 190, 30))
        if case .scrollBlit = separated {} else { Issue.record("Expected disjoint scroll blit, got \(separated)") }
        let overlap = plan(blur: SIMD4(400, 200, 200, 100))
        if case .all = overlap {} else { Issue.record("Overlapping backdrop should force a full paint") }
    }
}
