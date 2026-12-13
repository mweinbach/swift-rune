// crates/rune/src/window/surface/damage/scroll_tests.rs
import Testing
@testable import Rune

@Suite("Scroll damage matching and exposed pixels")
struct ScrollDamagePlanTests {
    let size: (UInt32, UInt32) = (1280, 720)
    let clear: SIMD4<Float> = SIMD4(0.06, 0.07, 0.09, 1)
    typealias F = SIMD4<Float>

    func rect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ radius: Float,
              _ fill: F, _ clip: F = NO_CLIP) -> RenderInstance {
        RenderInstance(rect: F(x,y,w,h), radii: F(repeating: radius), fill: fill,
                       params: F(0,KIND_RECT,0,1), clip: clip)
    }

    func glyph(_ x: Float, _ y: Float, _ tag: Float, _ clip: F) -> RenderInstance {
        RenderInstance(rect: F(x,y,8,14), fill: F(tag,0.85,0.9,1),
                       params: F(0,KIND_GLYPH,0,1), clip: clip)
    }

    func scene(_ offset: Float) -> [RenderInstance] {
        let clip = F(0,48,1280,720)
        var result = [
            rect(0,0,1280,48,0,F(0.1,0.1,0.12,1)), glyph(16,16,999,NO_CLIP),
            rect(0,48,1280,672,0,clear)
        ]
        for row in 0..<40 {
            let y = Float(48 + row * 24) - offset
            if y + 24 <= 48 || y >= 720 { continue }
            let shade: Float = 0.12 + Float(row % 5) * 0.02
            result.append(rect(16,y + 2,1248,20,4,F(shade,0.14,0.18,1),clip))
            for col in 0..<4 {
                result.append(glyph(Float(32 + col * 160), y + 5, Float(row * 10 + col), clip))
            }
        }
        return result
    }

    func plan(_ old: [RenderInstance], _ new: [RenderInstance], viewport: (UInt32, UInt32)? = nil,
              atlas: FrameDamageGlyphAtlas = .init(), images: [DirtyAtlasRect] = [], allow: Bool = true)
        -> FrameDamagePlan {
        var d = FrameDamage()
        let target = viewport ?? size
        let first = d.plan(instances: old, size: target, clear: clear, swap: 1,
                           forceWholeFrames: false, allowScroll: allow)
        if case .all = first {} else { Issue.record("Initial frame must be complete") }
        return d.planWithImages(instances: new, size: target, clear: clear, swap: 1, atlas: atlas,
                                forceWholeFrames: false, dirtyImages: images, allowScroll: allow).plan
    }

    @Test func verticalCopyPresentsTheShiftAndRedrawsOnlyANarrowStrip() {
        let old = scene(0), next = scene(24)
        let proposal = plan(old, next)
        var d = FrameDamage()
        _ = d.plan(instances: old, size: size, clear: clear, swap: 1, forceWholeFrames: false, allowScroll: true)
        let sampled = d.plan(instances: next, size: size, clear: clear, swap: 1,
                             forceWholeFrames: false, allowScroll: true)
        #expect(sampled == proposal)
        guard case let .scrollBlit(blit, draw, present) = proposal else {
            Issue.record("Expected vertical scroll copy, got \(proposal)")
            return
        }
        #expect(blit.isValidFor(size) && blit.height >= 500)
        #expect(blit.delta() == (0, -24))
        let area = draw.reduce(UInt64(0)) { $0 + UInt64($1.z) * UInt64($1.w) }
        #expect(area * 100 < 15 * 1280 * 720)
        #expect(draw.contains { r in r.x <= 32 && r.x + r.z >= 1200 && r.y <= 698 && r.y + r.w >= 718 })
        let target = blit.dstRectI32()
        #expect(present.contains { p in p.x <= target.x && p.y <= target.y && p.z >= target.z && p.w >= target.w })
        #expect(d.seen == SIMD4<UInt32>(clamping: target))
    }

    @Test func horizontalSidebarResizePreservesCommonSolidInterior() {
        func build(_ width: Float) -> [RenderInstance] {
            let clip = F(width,40,1912,1060)
            var result = [
                rect(0,0,1920,1080,0,F(0.05,0.06,0.08,1)),
                rect(0,40,width,1020,0,F(0.08,0.09,0.11,1)),
                rect(width,40,1912-width,1020,10,F(0.12,0.13,0.16,1))
            ]
            for row in 0..<24 {
                let y = Float(64 + row * 40)
                result.append(rect(width + 48,y,1400,30,6,F(0.16,0.17,0.21,1),clip))
                for col in 0..<8 {
                    let x = width + Float(64 + col * 140)
                    result.append(glyph(x,y + 8,Float(row * 16 + col),clip))
                }
            }
            return result
        }
        let proposal = plan(build(252), build(240), viewport: (1920,1080))
        guard case let .scrollBlit(blit, draw, _) = proposal else {
            Issue.record("Expected horizontal scroll copy, got \(proposal)")
            return
        }
        #expect(blit.isValidFor((1920,1080)))
        #expect(blit.width >= 1200)
        #expect(blit.delta() == (-12, 0))
        let area = draw.reduce(UInt64(0)) { $0 + UInt64($1.z) * UInt64($1.w) }
        #expect(area * 100 < 15 * 1920 * 1080)
    }

    @Test func atlasOverwritesDirtyImagesEffectsAndFractionalShiftsAreRejected() {
        let a = scene(0), b = scene(24)
        func expectFull(_ p: FrameDamagePlan, at location: SourceLocation = #_sourceLocation) {
            if case .all = p { return }
            Issue.record("An unsafe scroll yielded \(p)", sourceLocation: location)
        }
        for kind in [KIND_BACKDROP_BLUR, KIND_EFFECT] {
            let effect = RenderInstance(rect: F(100,100,200,120), params: F(8,kind,0,1))
            expectFull(plan(a + [effect], b + [effect]))
        }
        let layer = RenderInstance.beginLayer(bounds: F(0,48,1280,672), clip: NO_CLIP, spec: .init(blur: 4))
        expectFull(plan([layer] + a + [.endLayer()], [layer] + b + [.endLayer()]))
        expectFull(plan(a,b,atlas: .init(dirtyRows: true)))
        expectFull(plan(a,b,atlas: .init(pendingFills: true)))
        var cached = RenderInstance.beginLayer(bounds: F(0,48,1280,672), clip: NO_CLIP)
        cached.params.w = 1
        func tile(_ y: Float) -> RenderInstance {
            .init(rect: F(64,y,64,64), fill: F(repeating: 1),
                  params: F(0,KIND_IMAGE,0,0), uv: F(0,0,64,64), clip: NO_CLIP)
        }
        let upload = DirtyAtlasRect(page: 0, rect: [0,0,64,64], slot: [0,0,64,64])
        expectFull(plan(a + [cached, tile(96), .endLayer()], b + [cached, tile(72), .endLayer()],
                        images: [upload]))
        let other = plan(a, b, images: [upload])
        if case .scrollBlit = other {} else { Issue.record("Unused atlas page prevented a safe copy") }
        expectFull(plan(a,scene(12.5)))
        expectFull(plan(a,b,allow: false))
        let append = plan(a,b,atlas: .init(rasterized: 12,dirtyRows: true))
        if case .scrollBlit = append {} else { Issue.record("Safe appended glyphs blocked \(append)") }
    }

    @Test func imageRepairOutsideTheBlitCannotCrossAStationaryBlur() {
        let image = RenderInstance(rect: F(96, 8, 16, 16), fill: F(repeating: 1),
                                   params: F(0, KIND_IMAGE, 0, 0), uv: F(0, 0, 16, 16), clip: NO_CLIP)
        let blur = RenderInstance(rect: F(90, 6, 30, 20), params: F(2, KIND_BACKDROP_BLUR, 0, 1), clip: NO_CLIP)
        let old = scene(0) + [image, blur]
        let new = scene(24) + [image, blur]
        let clean = plan(old, new)
        if case .scrollBlit = clean {} else { Issue.record("Disjoint stationary blur blocked a safe scroll") }
        let upload = DirtyAtlasRect(page: 0, rect: [0,0,16,16], slot: [0,0,16,16])
        let changed = plan(old, new, images: [upload])
        if case .all = changed {} else { Issue.record("An upload under a blur needs a full render") }
    }

    @Test func stationaryMiddleBlurCarvesCopyAndChecksAllRepairs() {
        let footer = F(940,620,260,60)
        func build(_ offset: Float, _ blur: F?, wide: Bool = false) -> [RenderInstance] {
            let clip = F(0,48,1280,720)
            var result = [rect(0,0,1280,48,0,F(0.1,0.1,0.12,1)), rect(0,48,1280,672,0,clear)]
            for row in 0..<40 {
                let y = Float(48 + row * 24) - offset
                if y + 24 <= 48 || y >= 720 { continue }
                let shade: Float = 0.12 + Float(row % 5) * 0.02
                result.append(rect(16,y + 2,row < 20 || wide ? 1228 : 864,20,4,F(shade,0.14,0.18,1),clip))
                for col in 0..<4 {
                    result.append(glyph(Float(32 + col * 160), y + 5, Float(row * 10 + col), clip))
                }
            }
            if let blur {
                result.append(RenderInstance(rect: blur, params: F(4,KIND_BACKDROP_BLUR,0,1), clip: NO_CLIP))
            }
            result.append(rect(1268,80 + offset,8,48,3,F(0.45,0.48,0.55,1)))
            return result
        }

        let old = build(0, footer), next = build(24, footer)
        let outcome = plan(old, next)
        guard case let .scrollBlit(blit, draw, _) = outcome else {
            Issue.record("Expected a copy clear of the footer blur, got \(outcome)")
            return
        }
        #expect(blit.delta() == (0, -24))
        #expect(blit.dstY + blit.height <= 581)
        #expect(blit.srcY + blit.height <= 605)
        for r in draw {
            let repair = SIMD4(r.x, r.y, r.x+r.z, r.y+r.w)
            #expect(FrameDamage.intersectRect(repair, SIMD4(925,605,1215,695)) == nil)
        }
        let center = F(520,320,240,40)
        for (a, b) in [(build(0, footer, wide: true), build(24, footer, wide: true)),
                       (old, build(24, F(940,621,260,60))), (build(0, nil), next),
                       (build(0, center), build(24, center))] {
            if case .scrollBlit = plan(a, b) { Issue.record("Unsafe copy across a sampling hazard") }
        }
    }

    @Test func stationaryControlsAreCarvedOutOfTheCopy() {
        let controls = [
            rect(0,48,1280,48,0,F(0.14,0.15,0.18,1)),
            rect(120,620,1040,92,10,F(0.16,0.17,0.2,1))
        ]
        let proposal = plan(scene(0) + controls, scene(24) + controls)
        guard case let .scrollBlit(blit, _, _) = proposal else {
            Issue.record("Expected scroll between stationary controls, got \(proposal)")
            return
        }
        #expect(blit.delta() == (0, -24))
        #expect(blit.dstY >= 96)
        #expect(blit.dstY + blit.height <= 620)
    }

    @Test func movingOpacityClipDirtiesStationaryChildOutsideCopy() {
        func build(_ offset: Float) -> [RenderInstance] {
            let y = 36 - offset
            return scene(offset) + [
                rect(0,48,1280,52,0,F(0.14,0.15,0.18,1)),
                .beginLayer(bounds: F(0,y,1280,640), clip: F(0,y,1280,720), spec: .init(opacity: 0.75)),
                rect(200,8,200,28,0,F(0.4,0.5,0.8,1)),
                .endLayer()
            ]
        }
        let proposal = plan(build(0), build(24))
        guard case let .scrollBlit(blit, draw, _) = proposal else {
            Issue.record("Expected clipped scope scroll, got \(proposal)")
            return
        }
        #expect(blit.dstY >= 100)
        #expect(draw.contains { $0.x <= 250 && 250 < $0.x + $0.z && $0.y <= 20 && 20 < $0.y + $0.w })
    }
}
