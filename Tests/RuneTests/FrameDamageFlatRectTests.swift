// crates/rune/src/window/surface/damage/flat_rect_tests.rs
import Foundation
import Testing
@testable import Rune

@Suite("Opaque rectangle damage preserves the common painted interior")
struct FrameDamageFlatRectTests {
    typealias F = SIMD4<Float>
    typealias R = SIMD4<UInt32>
    typealias Size = (UInt32, UInt32)
    let size: Size = (1920,1080)
    let clear = F(0.08,0.09,0.11,1)
    let fill = F(0.12,0.13,0.16,1)

    func panel(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ radius: Float, _ color: F) -> RenderInstance {
        RenderInstance(rect: F(x,y,w,h), radii: F(repeating: radius), fill: color, params: F(0,KIND_RECT,0,1))
    }

    func glyph(_ x: Float, _ y: Float, _ tag: Float) -> RenderInstance {
        RenderInstance(rect: F(x,y,8,14), fill: F(tag,0.85,0.9,1), params: F(0,KIND_GLYPH,0,1))
    }

    func covered(_ rects: [R], _ x: UInt32, _ y: UInt32) -> Bool {
        rects.contains { $0.x <= x && x < $0.z && $0.y <= y && y < $0.w }
    }

    func plan(_ old: [RenderInstance], _ new: [RenderInstance], _ bounds: Size? = nil) -> FrameDamagePlan {
        var d = FrameDamage()
        _ = d.plan(instances: old, size: bounds ?? size, clear: clear, swap: 1, forceWholeFrames: false)
        return d.plan(instances: new, size: bounds ?? size, clear: clear, swap: 1, forceWholeFrames: false)
    }

    func compare(_ old: [RenderInstance], _ new: [RenderInstance], _ bounds: Size? = nil) -> FrameDamageArea {
        var a = FrameDamageScratch(), b = FrameDamageScratch()
        let fast = FrameDamage.changed(oldFull: old, newFull: new, size: bounds ?? size, scratch: &a)
        let general = FrameDamage.changedWithOcclusion(old: old, new: new, size: bounds ?? size, scratch: &b,
                                                      allowOcclusion: true, allowFast: false).area
        #expect(fast == general)
        #expect(a.counts.capacity == 0)
        return fast
    }

    func strips(_ result: FrameDamagePlan) -> [R] {
        guard case let .part(draw, present) = result else {
            Issue.record("Expected thin partial redraw, received \(result)")
            return []
        }
        #expect(!draw.isEmpty && draw.count <= FrameDamage.maxRects)
        return present.map { R(clamping: $0) }
    }

    var before: RenderInstance { panel(252,40,1660,1020,10,fill) }
    var after: RenderInstance { panel(240,40,1672,1020,10,fill) }
    var blur: RenderInstance {
        RenderInstance(rect: F(0,0,1920,1080), fill: F(0,0,0,1), params: F(0,KIND_LAYER,4,0))
    }
    var end: RenderInstance { RenderInstance(params: F(0,KIND_LAYER_END,0,0)) }

    @Test func horizontalSlidePairsThePanelEvenWhenSidebarMounts() {
        let bg = panel(0,0,1920,1080,0,clear), chrome = glyph(16,12,1)
        let a = [bg,before,chrome], b = [bg,after,chrome]
        _ = compare(a,b)
        let rects = strips(plan(a,b))
        let pixels = rects.reduce(UInt64(0)) { $0 + FrameDamage.area64($1) }
        #expect(pixels * 100 < 8 * 1920 * 1080)
        let interior = R(264,42,1900,1058)
        for r in rects { #expect(FrameDamage.intersectRect(r, interior) == nil) }
        let points: [(UInt32,UInt32)] = [(240,500),(251,500),(261,42),(242,42),(1905,45),(1911,1058)]
        for (x,y) in points { #expect(covered(rects, x,y)) }
        let labels = (0..<20).map { glyph(12, Float(60+$0*20), Float(10+$0)) }
        for r in strips(plan(a, [bg] + labels + [after,chrome])) {
            #expect(FrameDamage.intersectRect(r, interior) == nil)
        }
    }

    @Test func verticalResizeAccountsForRoundAndContinuousCornersAndSparseRuns() {
        let view: Size = (1200,900)
        for radius in [Float(16),-16] {
            let a = panel(100,40,1000,640,radius,fill), b = panel(100,40,1000,668,radius,fill)
            let rects = strips(plan([a],[b],view))
            let pixels = rects.reduce(UInt64(0)) { $0 + FrameDamage.area64($1) }
            #expect(pixels * 100 < 15 * 1200 * 900)
            let reach = UInt32(ceilf(cornerExtent(radius)))
            let deep = R(104+reach,44+reach,1096-reach,676-reach)
            for r in rects { #expect(FrameDamage.intersectRect(r, deep) == nil) }
            #expect(covered(rects, 99+reach,679))
            #expect(covered(rects, 1100-reach,707))
            #expect(covered(rects, 600,695))
        }
        var a: [RenderInstance] = [], b: [RenderInstance] = []
        for i in 0..<24 {
            a.append(glyph(10,Float(50+i*18),Float(i+1)))
            b.append(glyph(10,Float(50+i*18),Float(i+100)))
        }
        a.append(panel(120,40,1040,820,10,fill))
        b.append(panel(108,40,1052,820,10,fill))
        guard case let .rects(rects) = compare(a,b,view) else {
            Issue.record("Expected sparse damage for the larger fast path")
            return
        }
        #expect(!covered(rects, 700,500))
        #expect(covered(rects, 114,400))
    }

    @Test func unsupportedPaintAndLayerStylesCannotHideChangedInteriors() {
        for edit in 0..<9 {
            var a = before, b = after
            switch edit {
            case 0: a.fill.w = 0.95; b.fill.w = 0.95
            case 1: a.fill.w = 1.1; b.fill.w = 1.1
            case 2: a.params.x = 1; b.params.x = 1; a.border = .one; b.border = .one
            case 3: a.params.z = 2; b.params.z = 2
            case 4: a.fade.x = 1; b.fade.x = 1
            case 5: a.fade.w = 12; b.fade.w = 12
            case 6: a.uv = F(0.15,0,0,-1); b.uv = a.uv
            case 7: b.fill.x = 0.25
            default: a.clip = F(252,40,1912,1060); b.clip = F(240,40,1912,1060)
            }
            #expect(plan([a],[b]) == .all("most of it changed"))
        }
        #expect(plan([blur,before,end],[blur,after,end]) == .all("most of it changed"))
        let a = [glyph(4,4,1),blur,before,end,glyph(1900,4,2)]
        let b = [glyph(4,4,3),blur,after,end,glyph(1900,4,4)]
        _ = compare(a,b)
        #expect(plan(a,b) == .all("most of it changed"))
    }

    @Test func interiorContentAndSiblingOrderRemainDirty() {
        let red = F(0.8,0.15,0.15,1), blue = F(0.15,0.25,0.85,1)
        let a = panel(700,400,120,36,6,red), b = panel(700,400,120,36,6,blue)
        let rects = strips(plan([before,a],[after,b]))
        #expect(covered(rects,760,418))
        #expect(!covered(rects,1200,600))
        let p = [panel(100,100,600,600,8,red), panel(400,200,600,600,8,blue)]
        let q = [panel(388,200,612,600,8,blue), panel(88,100,612,600,8,red)]
        guard case let .rects(changed) = compare(p,q,(1200,900)) else {
            Issue.record("Swapped panels should have bounded affected area")
            return
        }
        #expect(covered(changed,550,450) && covered(changed,650,500))

        let first = panel(400,220,500,420,0,red), anchor = glyph(20,20,7)
        let resized = panel(380,220,520,420,0,red), other = panel(500,280,500,420,0,blue)
        for fast in [false,true] {
            var scratch = FrameDamageScratch()
            let result = FrameDamage.changedWithOcclusion(old: [first,anchor,first,other],
                new: [resized,anchor,other,first], size: size, scratch: &scratch, allowOcclusion: true, allowFast: fast)
            if case let .rects(overlap) = result.area { #expect(covered(overlap,650,450)) }
        }
    }
}

extension FrameDamageFlatRectTests {
    @Test func balancedOpaqueScopesRetainTheSharedInterior() {
        let bounds = F(0, 0, 1920, 1080)
        let layer = RenderInstance.beginLayer(bounds: bounds, clip: bounds)
        let a = [glyph(4,4,1), layer, before, end, glyph(1900,4,2)]
        var b = [glyph(4,4,3), layer, after, end, glyph(1900,4,4)]
        _ = compare(a,b)
        let clean = R(264,42,1900,1058)
        for insert in [false, true] {
            if insert { b.insert(glyph(20,4,9), at: 1) }
            let rects = strips(plan(a,b))
            #expect(!rects.isEmpty)
            #expect(rects.allSatisfy { FrameDamage.intersectRect($0, clean) == nil })
        }
        b.remove(at: 1)
        for mode in 0...4 {
            var left = a, right = b
            switch mode {
            case 0: left[1].fill.w = 0.8
            case 1: left[1].params.z = 4
            case 2: left[1].roundClip(12, curve: .circular)
            case 3: left[1].params.x = 1
            default: left[1].clip.x = 200
            }
            right[1] = left[1]
            if mode == 4 { right[1].clip.x = 180 }
            var scratch = FrameDamageScratch()
            if case .rects(let r) = FrameDamage.changed(oldFull: left, newFull: right, size: size, scratch: &scratch) {
                #expect(covered(r, 900, 600))
            }
        }
    }

    @Test func unchangedDuplicateInAnotherLayerInvalidatesPairing() {
        let bounds = F(0, 0, 1920, 1080)
        let layer = RenderInstance.beginLayer(bounds: bounds, clip: bounds)
        let a = [glyph(4,4,1), layer, before, end, before, glyph(1900,4,2)]
        let b = [glyph(4,4,3), layer, before, end, after, glyph(1900,4,4)]
        if case .rects(let r) = compare(a, b) { #expect(covered(r, 900, 600)) }
    }
}

extension FrameDamageFlatRectTests {
    @Test func denseGlyphUpdatesStayLocalAroundAnOpaqueResizingPanel() {
        let left = panel(252,40,1600,1000,10,fill), right = panel(240,40,1612,1000,10,fill)
        var a = [left], b = [right]
        for i in 0..<1100 {
            let x = Float(280 + (i % 40) * 10), y = Float(80 + (i / 40) * 28)
            a.append(glyph(x,y,Float(i)))
            b.append(glyph(x - 12,y,Float(i)))
        }
        var scratch = FrameDamageScratch()
        func changed(_ old: [RenderInstance], _ new: [RenderInstance]) -> FrameDamageArea {
            FrameDamage.changed(oldFull: old, newFull: new, size: size, scratch: &scratch)
        }
        guard case let .rects(rects) = changed(a, b) else {
            Issue.record("Dense text and a resizing opaque panel need only local repairs")
            return
        }
        let area = rects.reduce(UInt64(0)) { $0 + FrameDamage.area64($1) }
        #expect(area * 100 < 35 * 1920 * 1080)
        #expect(rects.allSatisfy { FrameDamage.intersectRect($0, R(750,80,1820,1000)) == nil })

        var otherOld = left, otherNew = right
        otherOld.fill.x = 0.22
        otherNew.fill.x = 0.22
        #expect(changed(a + [otherOld], [otherNew] + b) == .many)
        #expect(changed([blur] + a + [end], [blur] + b + [end]) == .all)
        a[0].fill.w = 0.6
        b[0].fill.w = 0.6
        #expect(changed(a, b) == .many)
    }

    @Test func twoSmallTextPocketsAvoidAWindowSpanningUnion() {
        var a = [RenderInstance](), b = [RenderInstance]()
        for i in 0..<1100 {
            let j = i % 550
            let x = Float((i < 550 ? 40 : 1520) + (j % 25) * 9)
            let y = Float((i < 550 ? 40 : 800) + (j / 25) * (i < 550 ? 10 : 8))
            a.append(glyph(x, y, Float(i)))
            b.append(glyph(x, y, Float(5000+i)))
        }
        var scratch = FrameDamageScratch()
        guard case let .rects(rects) = FrameDamage.changed(oldFull: a, newFull: b, size: size, scratch: &scratch)
        else {
            Issue.record("Both text pockets should remain separate")
            return
        }
        let area = rects.reduce(UInt64(0)) { $0 + FrameDamage.area64($1) }
        #expect(area * 100 < 15 * 1920 * 1080)
        #expect(covered(rects, 41, 41) && covered(rects, 1521, 801))
    }
}
