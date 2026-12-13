// crates/rune/src/runtime/scroll/sticky_tests.rs, runtime/paint/shadow_tests.rs,
// tooling/trace_tests.rs.
import Foundation
import Testing
import RuneMotion
@testable import Rune

@Suite("Two-axis sticky corners")
struct StickyCornerTests {
    private func frame<S>(_ runtime: Runtime<S>, native: Bool, at time: Double) {
        if native { _ = runtime.renderFrame(at: time) }
        else { _ = runtime.frame(at: time) }
    }

    private func scroll<S>(
        _ runtime: Runtime<S>, _ x: Float, _ y: Float, native: Bool, at time: Double
    ) {
        runtime.update(at: time) { _, tx in tx.scrollToInstant("scroll", x: x, y: y) }
        frame(runtime, native: native, at: time)
    }

    @Test func composingAndReplacingIndependentConstraints() throws {
        let a: El<Void> = el().stickyTop(4).stickyLeft(6)
        let b: El<Void> = el().stickyLeft(6).stickyTop(4)
        #expect(a.stickyConfig == b.stickyConfig)
        #expect(a.layout.sticky == b.layout.sticky)
        let vertical: El<Void> = el().stickyTop(10).stickyLeft(20).stickyBottom(5)
        #expect(vertical.stickyConfig?.vertical == .bottom(5))
        #expect(vertical.stickyConfig?.horizontal == .left(20))
        let horizontal: El<Void> = el().stickyTopShowing(18).stickyLeft(20).stickyRight(8)
        #expect(horizontal.stickyConfig?.vertical == .top(18))
        #expect(horizontal.stickyConfig?.tail == true)
        #expect(horizontal.stickyConfig?.horizontal == .right(8))
        var pinned: El<Void> = el().stickyRight(.infinity)
        pinned.prepareStickyRow(pinnedOutOfWindow: nil)
        #expect(pinned.stickyConfig?.vertical == .top(0))
        #expect(pinned.stickyConfig?.horizontal == .right(0))
    }

    @Test(arguments: [false, true])
    func rightPinClampsBeforeDuringAndAfterParent(native: Bool) throws {
        struct Hits { var pin = 0, under = 0 }
        let rt = Runtime<Hits>(state: Hits(), viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
            let pin: El<Hits> = el().key("pin").absolute(x: 300, y: 0).size(60, 40)
                .bg(.white).stickyRight(10).onPress { $0.pin += 1 }
            let under: El<Hits> = el().key("under").absolute(x: 0, y: 0).size(360, 80)
                .onPress { $0.under += 1 }
            let band = col().key("band").absolute(x: 400, y: 0).size(360, 80).pl(20).children([pin, under])
            let track = col().key("track").size(1200, 200).shrink(0).child(band)
                .child(el().key("nan").absolute(x: 1140, y: 100).size(60, 20).stickyRight(.nan))
            return col().size(300, 200)
                .child(col().key("scroll").size(300, 200).shrink(0).scrollX().child(track))
                .child(el().key("no-scroll").size(50, 20).stickyRight(12))
        }
        frame(rt, native: native, at: 0)
        let before = try #require(rt.element(byKey: "pin"))
        #expect(before.rect[0] == 420)
        #expect(before.stuckXy == [-280, 0])
        #expect(before.stuck == -280)
        let nan = try #require(rt.element(byKey: "nan"))
        #expect(nan.rect[0] == 240)
        #expect(nan.stuckXY == Vec2(-900, 0))
        #expect(rt.element(byKey: "no-scroll")?.stuckXY == .zero)

        scroll(rt, 300, 0, native: native, at: 0.1)
        #expect(rt.element(byKey: "pin")?.rect == [230, 0, 60, 40])
        #expect(rt.element(byKey: "pin")?.stuckXY == Vec2(-170, 0))
        for (step, x) in [260, 150].enumerated() {
            let time = 0.2 + Double(step) * 0.02
            rt.pointerDown(at: Vec2(Float(x), 20), at: time)
            rt.pointerUp(at: Vec2(Float(x), 20), at: time + 0.01)
            frame(rt, native: native, at: time + 0.01)
            #expect(rt.state.pin == 1)
            #expect(rt.state.under == step)
        }
        scroll(rt, 470, 0, native: native, at: 0.3)
        let released = try #require(rt.element(byKey: "pin"))
        #expect(released.rect[0] == 230)
        #expect(released.stuckXY == .zero)
        #expect(released.stuckXY.x.sign == .plus)
        scroll(rt, 600, 0, native: native, at: 0.4)
        #expect(rt.element(byKey: "pin")?.rect[0] == 100)
        #expect(rt.element(byKey: "pin")?.stuckXY == .zero)
    }

    @Test(arguments: [false, true])
    func rtlParentMirrorsBothPinsUnlessPhysical(native: Bool) throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(300, 120), pixelScale: 1) { _, _ in
            let band: El<Void> = row().key("band").size(900, 120).shrink(0)
                .child(el().key("lead").size(100, 40).bg(.white).stickyLeft())
                .child(el().key("mid").size(700, 40))
                .child(el().key("trail").size(100, 40).bg(.white).stickyRight())
                .child(el().key("phys-right").absolute(x: 800, y: 40).size(100, 40).stickyRight().unmirrored())
                .child(el().key("phys-left").absolute(x: 0, y: 40).size(100, 40).stickyLeft().unmirrored())
                .child(el().key("island").dir(.ltr).absolute(x: 0, y: 80).size(100, 40).stickyLeft())
            return col().key("scroll").size(300, 120).dir(.rtl).scrollX().child(band)
        }
        frame(rt, native: native, at: 0)
        for x: Float in [0, 250, 600] {
            if x > 0 { scroll(rt, x, 0, native: native, at: Double(x) / 1000) }
            for key in ["lead", "phys-right", "island", "trail", "phys-left"] {
                let right = key != "trail" && key != "phys-left"
                let node = try #require(rt.element(byKey: key))
                #expect(node.rect[0] == (right ? 200 : 0), "\(key) at \(x)")
                #expect(node.stuckXy == [right ? -x : 600 - x, 0], "\(key) at \(x)")
            }
        }
    }

    @Test(arguments: [false, true])
    func mirroredShadowOffsetsAndOpacity(native: Bool) throws {
        for cached in [false, true] {
            for physical in [false, true] {
                for direction in [Direction.ltr, .rtl] {
                    let rt = Runtime<Void>(state: (), viewport: Vec2(300, 120), pixelScale: 1) { _, _ in
                        func build() -> El<Void> {
                            var lead: El<Void> = el().key("lead").size(100, 40).bg(.white.alpha(0.5)).stickyLeft()
                                .stuckShadow(Shadow(x: 4, y: 1, blur: 8, color: .black))
                                .stuckShadow(Shadow(x: 0, y: 2, blur: 6, color: .black))
                                .stuckShadow(Shadow(x: 2, y: 3, blur: 4, spread: 1, color: .black, inset: true))
                            if physical { lead = lead.absolute(x: 0, y: 0).unmirrored() }
                            return row().key("band").size(900, 120).shrink(0).child(lead).child(el().size(800, 40))
                        }
                        let band = cached ? memo("memo", deps: 1) { build() } : build()
                        return col().key("scroll").size(300, 120).dir(direction).scrollX().child(band)
                    }
                    frame(rt, native: native, at: 0)
                    scroll(rt, 120, 0, native: native, at: 0.1)
                    let lead = try #require(rt.element(byKey: "lead"))
                    let mirrored = direction == .rtl && !physical
                    #expect(lead.rect[0] == (mirrored ? 200 : 0))
                    let shadows = try #require(rt.presentedPose("lead")?.shadows)
                    try #require(shadows.count == 3)
                    #expect(shadows[0].x == (mirrored ? -4 : 4))
                    #expect(shadows[1].x.bitPattern == Float.zero.bitPattern)
                    #expect(shadows[2].x == (mirrored ? -2 : 2))
                    #expect(shadows[2].inset && shadows[2].spread == 1)
                    #expect(shadows.allSatisfy { $0.color.a == 1 })
                }
            }
        }
    }

    @Test(arguments: [false, true])
    func cornersWinHitTestingAndAnchorOnBothAxes(native: Bool) throws {
        struct Hits { var keys: [String] = [] }
        let rt = Runtime<Hits>(state: Hits(), viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
            let shadow = Shadow(y: 2, blur: 4, color: .black)
            let tl: El<Hits> = el().key("tl").absolute(x: 0, y: 0).size(80, 30).bg(.white)
                .stickyTop(4).stickyLeft(6).stuckShadow(shadow).onPress { $0.keys.append("tl") }
            let tz: El<Hits> = el().key("tz").absolute(x: 0, y: 0).size(40, 20)
                .stickyTop().stickyLeft().stuckShadow(shadow)
            let tr: El<Hits> = el().key("tr").absolute(x: 820, y: 0).size(80, 30).bg(.white)
                .stickyTop(4).stickyRight(6).onPress { $0.keys.append("tr") }
            let br: El<Hits> = el().key("br").absolute(x: 820, y: 570).size(80, 30).bg(.white)
                .stickyBottom(5).stickyRight(6).onPress { $0.keys.append("br") }
            let under: El<Hits> = el().key("under").absolute(x: 0, y: 0).size(900, 600)
                .onPress { $0.keys.append("under") }
            let canvas = col().key("canvas").size(900, 600).shrink(0).children([tl, tz, tr, br, under])
            return col().size(300, 200)
                .child(col().key("scroll").size(300, 200).scrollXY().child(canvas))
                .child(el().key("pop").size(40, 20).anchored("tr", side: .bottom, align: .start, gap: 2))
        }
        frame(rt, native: native, at: 0)
        scroll(rt, 100, 0, native: native, at: 0.1)
        let horizontal = try #require(rt.element(byKey: "tz"))
        #expect(horizontal.rect == [0, 0, 40, 20])
        #expect(horizontal.stuck == 100)
        #expect(horizontal.stuckXy == [100, 0])
        scroll(rt, 100, 2, native: native, at: 0.2)
        let both = try #require(rt.element(byKey: "tz"))
        #expect(both.stuck == 2)
        #expect(both.stuckXy == [100, 2])
        #expect(rt.presentedPose("tz")?.shadows.first?.color.a == 1)
        #expect(rt.presentedShadowsByPath()[both.path]?.first?.color.a == 1)

        scroll(rt, 200, 150, native: native, at: 0.3)
        let tl = try #require(rt.element(byKey: "tl"))
        #expect(tl.rect == [6, 4, 80, 30])
        #expect(tl.stuck == 154)
        #expect(tl.stuckXy == [206, 154])
        let tr = try #require(rt.element(byKey: "tr"))
        #expect(tr.rect == [214, 4, 80, 30])
        #expect(tr.stuck == 154)
        #expect(tr.stuckXy == [-406, 154])
        let br = try #require(rt.element(byKey: "br"))
        #expect(br.rect == [214, 165, 80, 30])
        #expect(br.stuck == -255)
        #expect(br.stuckXy == [-406, -255])
        #expect(rt.element(byKey: "pop")?.rect == [214, 36, 40, 20])
        for (step, point) in [Vec2(40, 18), Vec2(254, 18), Vec2(254, 180), Vec2(150, 100)].enumerated() {
            let time = 0.4 + Double(step) * 0.1
            rt.pointerDown(at: point, at: time)
            rt.pointerUp(at: point, at: time + 0.01)
            frame(rt, native: native, at: time + 0.01)
        }
        #expect(rt.state.keys == ["tl", "tr", "br", "under"])
    }

    @Test(arguments: [false, true])
    func distinctViewportsForEachAxis(native: Bool) throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
            let canvas: El<Void> = col().size(700, 300).shrink(0).child(
                el().key("pin").absolute(x: 620, y: 0).size(80, 30).stickyTop().stickyRight()
            )
            let horizontal = col().key("hscroll").size(300, 300).scrollX().child(canvas)
            return col().key("vscroll").size(300, 200).scrollY().child(
                col().wFull().h(700).shrink(0).child(el().wFull().h(50)).child(horizontal)
            )
        }
        frame(rt, native: native, at: 0)
        rt.update(at: 0.1) { _, tx in
            tx.scrollToInstant("vscroll", x: 0, y: 120)
            tx.scrollToInstant("hscroll", x: 150, y: 0)
        }
        frame(rt, native: native, at: 0.1)
        let pin = try #require(rt.element(byKey: "pin"))
        #expect(pin.rect == [220, 0, 80, 30])
        #expect(pin.stuckXy == [-250, 70])
        #expect(pin.stuck == 70)
    }

    @Test func bothStickyEdgesAreExemptFromScrollFade() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(200, 200), pixelScale: 1) { _, _ in
            let pin: El<Void> = el().key("pin").absolute(x: 540, y: 40).size(40, 24)
                .bg(Color(r: 1, g: 0, b: 0)).stickyTop().stickyRight()
            return col().key("scroll").size(200, 200).scrollXY().scrollEdgeFade(16)
                .child(col().size(600, 600).shrink(0).child(pin))
        }
        _ = rt.renderFrame(at: 0)
        rt.update(at: 0.1) { _, tx in tx.scrollToInstant("scroll", x: 100, y: 100) }
        let frame = rt.renderFrame(at: 0.1)
        let pin = try #require(frame.instances.first { $0.fill.x > 0.99 && $0.fill.y == 0 })
        let widths = unpackFade(pin.fade).width
        #expect(widths.y == 0)
        #expect(widths.z == 0)
        #expect(abs(widths.x - 16) < 0.05)
        #expect(abs(widths.w - 16) < 0.05)
    }

    @Test(arguments: [false, true])
    func shiftMetadataIsLocalAndOmittedAtRest(native: Bool) throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(200, 120), pixelScale: 1) { _, _ in
            let badge: El<Void> = el().key("badge").size(10, 12).stuckReveal(8).bg(.white)
            let pin = el().key("corner").absolute(x: 440, y: 0).size(60, 24).stickyTop().stickyRight().child(badge)
            return col().key("scroll").size(200, 120).scrollXY().child(
                col().size(500, 400).shrink(0).child(pin)
            )
        }
        func info(_ key: String) throws -> [String: Any] {
            let elements = try #require(rt.enrichedTreeJSON()["elements"] as? [[String: Any]])
            return try #require(elements.first { $0["key"] as? String == key })
        }
        frame(rt, native: native, at: 0)
        scroll(rt, 150, 0, native: native, at: 0.1)
        let horizontal = try info("corner")
        #expect((horizontal["stuck"] as? NSNumber)?.floatValue == -150)
        #expect((horizontal["stuckXy"] as? [NSNumber])?.map(\.floatValue) == [-150, 0])
        scroll(rt, 150, 40, native: native, at: 0.2)
        let corner = try info("corner")
        #expect((corner["stuck"] as? NSNumber)?.floatValue == 40)
        #expect((corner["stuckXy"] as? [NSNumber])?.map(\.floatValue) == [-150, 40])
        #expect(try info("badge")["stuckXy"] == nil)
        #expect(rt.element(byKey: "badge")?.opacity == 1)
        scroll(rt, 296, 2, native: native, at: 0.3)
        #expect(rt.element(byKey: "badge")?.opacity == 0.5)
        scroll(rt, 300, 0, native: native, at: 0.4)
        let resting = try info("corner")
        #expect(resting["stuck"] == nil)
        #expect(resting["stuckXy"] == nil)
        #expect(rt.element(byKey: "badge")?.opacity == 0)
    }

    @Test func cachedAndFreshRasterAgreeDuringTwoAxisScrolling() throws {
        func makeRuntime() -> Runtime<Void> {
            Runtime<Void>(state: (), viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
                let corner: El<Void> = row().key("corner").absolute(x: 340, y: 0).size(80, 32)
                    .bg(.white).stickyTop().stickyRight().child(el().key("badge").size(20, 12).bg(.black))
                let band = col().key("band").absolute(x: 150, y: 80).size(420, 260).child(corner)
                    .child(el().key("item").absolute(x: 10, y: 60).size(100, 40).bg(.black))
                let canvas = col().key("canvas").size(900, 600).shrink(0).child(band)
                    .child(el().key("trail").absolute(x: 820, y: 400).size(80, 30).bg(.white).stickyBottom().stickyRight())
                return col().key("scroll").size(300, 200).scrollXY().child(canvas)
            }
        }
        let copy = makeRuntime(), fresh = makeRuntime()
        _ = copy.renderFrame(at: 0)
        _ = fresh.renderFrame(at: 0)
        let offsets: [(Float, Float)] = [(0, 0), (120, 0), (120, 100), (240, 180), (450, 350), (600, 400), (180, 90)]
        for (index, pair) in offsets.enumerated() {
            let (x, y) = pair
            let now = Double(index + 1) / 60
            for rt in [copy, fresh] {
                rt.update(at: now) { _, tx in tx.scrollToInstant("scroll", x: x, y: y) }
            }
            let a = copy.renderFrame(at: now)
            let sample = fresh.stepToFrameOutput(at: now)
            let b = fresh.buildRenderFrame(frameOut: sample, now: now, publishHitGeometry: true,
                                           freshRaster: true, fromMountedScene: true)
            let identical = a.instances.withUnsafeBytes { lhs in
                b.instances.withUnsafeBytes { rhs in lhs.elementsEqual(rhs) }
            }
            #expect(identical, "step \(index) at (\(x), \(y))")
            #expect(copy.stuckShiftsByPath == fresh.stuckShiftsByPath)
            #expect(copy.elements().map(\.rect) == fresh.elements().map(\.rect))
            for element in copy.elements() {
                let lhs = copy.hitGeometryByPath[element.path]
                let rhs = fresh.hitGeometryByPath[element.path]
                #expect(lhs?.rect == rhs?.rect)
                #expect(lhs?.clipRect == rhs?.clipRect)
                #expect(lhs?.paintOrder == rhs?.paintOrder)
            }
        }
    }
}
