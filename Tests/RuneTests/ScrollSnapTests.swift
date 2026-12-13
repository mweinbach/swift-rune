import Testing
import RuneMotion
@testable import Rune

@Suite("Scroll snap geometry and settlement")
struct ScrollSnapTests {
    private typealias Interval = ScrollSnapInterval

    private struct State {
        var type: ScrollSnapType = .yMandatory
        var horizontal = false
        var rtl = false
        var height: Float = 200
        var sizes: [Float] = [200, 200, 200, 200, 200]
        var alignment: ScrollSnapAlign = .start
        var stop: Int?
        var padding: SIMD4<Float>?
        var fallback: Float = 0
        var margin: Float = 0
        var erased = false
        var reports: [String?] = []
    }

    private func setup(_ initial: State = State(), onScroll: @escaping (ScrollPos) -> Void = { _ in }) -> Runtime<State> {
        let rt = Runtime<State>(state: initial, viewport: Vec2(300, initial.height), pixelScale: 1) { state, _ in
            let children = state.sizes.enumerated().map { index, size -> El<State> in
                var item = El<State>().key("s\(index)").shrink(0)
                item = state.horizontal ? item.size(size, state.height) : item.size(300, size)
                item.setScrollSnapAlign(state.alignment)
                if index == state.stop { item.setScrollSnapStop(.always) }
                if index == 1 { item.setScrollSnapMarginSides([state.margin, 0, 0, 0]) }
                return item
            }
            var viewport: El<State> = state.horizontal ? row().scrollX() : col().scrollY()
            viewport = viewport.key("vp").size(300, state.height).focusable().dir(state.rtl ? .rtl : .ltr)
                .scrollSnapType(state.type).scrollMargin(state.fallback).children(children).onScrollOffset(onScroll)
            if let padding = state.padding { viewport.setScrollPaddingSides(padding) }
            if state.erased {
                return viewport.onScrollSnapHandler(.new { (s: inout State, key) in
                    s.reports.append(key)
                    return false
                })
            }
            return viewport.onScrollSnapIf { s, key in
                s.reports.append(key)
                return false
            }
        }
        _ = rt.frame(at: 0)
        frames(rt)
        return rt
    }

    private func frames<S>(_ rt: Runtime<S>, _ count: Int = 2) {
        for _ in 0..<count { _ = rt.frame(at: rt.currentTime + 1.0 / 60) }
    }

    private func move(_ rt: Runtime<State>, _ offset: Float) {
        rt.update { state, tx in
            if state.horizontal { tx.scrollToX("vp", offset) }
            else { tx.scrollToY("vp", offset) }
        }
        frames(rt)
    }

    @Test func coldStorageAndSanitization() {
        let plain = El<Int>()
        #expect(plain.scrollSnapSpec == nil)
        #expect(plain.scrollSnapType(.none).scrollSnapAlign(.none).scrollSnapSpec == nil)
        var configured = plain.scrollSnapType(.xMandatory).scrollSnapAlignXY(.end, .center)
        #expect(configured.scrollSnapSpec?.type.snapsX == true)
        #expect(configured.scrollSnapSpec?.type.snapsY == false)
        configured.setScrollSnapType(.none)
        configured.setScrollSnapAlign(.none)
        #expect(configured.scrollSnapSpec == nil)
        configured.setScrollPaddingSides([.nan, -1, .infinity, 14])
        configured.setScrollSnapMarginSides([-8, .nan, 14, -0.0])
        #expect(configured.scrollSnapSpec?.padding == SIMD4<Float>(0, 0, 0, 14))
        #expect(configured.scrollSnapSpec?.margin == SIMD4<Float>(-8, 0, 14, 0))
        #expect(configured.scrollSnapSpec?.margin[3].sign == .plus)
        #expect(plain.scrollSnapSpec == nil)
    }

    @Test func physicalMarginsLogicalDirectionAndDegeneratePorts() {
        let view = MotionRect.fromXYWH(10, 20, 300, 200)
        let padding: SIMD4<Float> = [20, 15, 10, 25]
        let port = Interval.port(view, padding: padding, rtl: false, horizontal: false)
        let item = MotionRect.fromXYWH(10, 220, 300, 100)
        let area = Interval.area(item, in: view, margin: [10, 0, 5, 0], rtl: false, horizontal: false, origin: 0)
        #expect(port == Interval(20, 190))
        #expect(area == Interval(190, 305))
        for (mode, expected): (ScrollSnapAlign, Double) in [(.start, 170), (.center, 142.5), (.end, 115)] {
            #expect(port.target(area, align: mode, maximum: 500, intended: 0, mandatory: true)?.offset == expected)
        }
        let collapsed = Interval.port(view, padding: [150, 0, 150, 0], rtl: false, horizontal: false)
        #expect(collapsed == Interval(100, 100))
        #expect(collapsed.threshold(.yProximity) == 0)
        let px = Interval.port(view, padding: padding, rtl: true, horizontal: true)
        let ax = Interval.area(.fromXYWH(110, 20, 100, 100), in: view,
                               margin: [0, 5, 0, 10], rtl: true, horizontal: true, origin: 0)
        #expect(px == Interval(15, 275))
        #expect(ax == Interval(95, 210))
        #expect(px.target(ax, align: .start, maximum: 500, intended: 0, mandatory: true)?.offset == 80)
        #expect(Interval(0, 1200).threshold(.yProximity) == 200)
        #expect(Interval(0, 300).threshold(.yProximity) == 100)
        #expect(Interval(0, 300).threshold(.yMandatory).isInfinite)
    }

    @Test func mandatoryAndProximityReportOnlyRestingKeys() {
        let rt = setup(State(sizes: [200, 200, 200, 200]))
        #expect(rt.state.reports == ["s0"])
        move(rt, 140)
        #expect(rt.scrollOffset(forKey: "vp").y == 200)
        #expect(rt.state.reports == ["s0", "s1"])
        rt.update { _, tx in tx.scrollTo("vp", x: 0, y: 430) }
        frames(rt, 90)
        #expect(rt.scrollOffset(forKey: "vp").y == 400)
        move(rt, 9999)
        #expect(rt.scrollOffset(forKey: "vp").y == 600)
        #expect(rt.state.reports == ["s0", "s1", "s2", "s3"])

        let proximity = setup(State(type: .yProximity, height: 300, sizes: [400, 400, 400]))
        move(proximity, 200)
        #expect(proximity.scrollOffset(forKey: "vp").y == 200)
        move(proximity, 340)
        #expect(proximity.scrollOffset(forKey: "vp").y == 400)
        #expect(proximity.state.reports == ["s0", nil, "s1"])
    }

    @Test func alignmentAndExplicitPaddingOverride() {
        let sizes: [Float] = [100, 100, 100, 100]
        let centered = setup(State(sizes: sizes, alignment: .center))
        for (request, expected): (Float, Float) in [(40, 50), (160, 150), (190, 200)] {
            move(centered, request)
            #expect(centered.scrollOffset(forKey: "vp").y == expected)
        }
        let legacy = setup(State(sizes: sizes, fallback: 20, margin: 10))
        move(legacy, 80)
        #expect(legacy.scrollOffset(forKey: "vp").y == 70)
        legacy.update { s, _ in s.padding = .zero }
        frames(legacy)
        #expect(legacy.scrollOffset(forKey: "vp").y == 90)
        let end = setup(State(sizes: sizes, alignment: .end, padding: [0, 0, 16, 0]))
        move(end, 120)
        #expect(end.scrollOffset(forKey: "vp").y == 116)
    }

    @Test func flingTargetsOneItemMonotonicallyAndReportsMomentum() {
        var sources: [ScrollSource] = []
        let rt = setup { sources.append($0.source) }
        rt.fling(vy: -800, at: Vec2(100, 100), now: rt.currentTime)
        var y: Float = 0
        for _ in 0..<90 {
            frames(rt, 1)
            let current = rt.scrollOffset(forKey: "vp").y
            #expect(current >= y - 1e-4)
            #expect(current <= 400.001)
            y = current
        }
        #expect(y == 400)
        #expect(rt.state.reports == ["s0", "s2"])
        #expect(sources.contains(.momentum))
    }

    @Test func alwaysStopBlocksSkippingInBothDirections() {
        for type: ScrollSnapType in [.yMandatory, .yProximity] {
            let rt = setup(State(type: type, stop: 1))
            rt.fling(vy: -2400, at: Vec2(100, 100), now: rt.currentTime)
            frames(rt, 90)
            #expect(rt.scrollOffset(forKey: "vp").y == 200)
            move(rt, 800)
            rt.fling(vy: 2400, at: Vec2(100, 100), now: rt.currentTime)
            frames(rt, 90)
            #expect(rt.scrollOffset(forKey: "vp").y == 200)
        }
    }

    @Test func horizontalViewportUsesLogicalStartAndWheelDirection() {
        for rtl in [false, true] {
            let rt = setup(State(type: .xMandatory, horizontal: true, rtl: rtl, sizes: [300, 300, 300, 300]))
            #expect(rt.state.reports == ["s0"])
            move(rt, 260)
            #expect(rt.scrollOffset(forKey: "vp").x == 300)
            rt.wheelEvent(WheelEvent(dx: rtl ? 60 : -60, dy: 0, notch: true, x: 100, y: 100), now: rt.currentTime)
            frames(rt, 60)
            #expect(rt.scrollOffset(forKey: "vp").x == 600)
            rt.fling(vx: rtl ? 600 : -600, vy: 0, at: Vec2(100, 100), now: rt.currentTime)
            frames(rt, 90)
            #expect(rt.scrollOffset(forKey: "vp").x == 900)
            #expect(rt.state.reports == ["s0", "s1", "s2", "s3"])
        }
    }

    @Test func wheelPhaseDefersSettlementUntilRelease() {
        let rt = setup()
        rt.setTrackpadMomentum(false)
        rt.wheelBegan(now: rt.currentTime)
        for (delta, expected): (Float, Float) in [(-70, 70), (-60, 130)] {
            let event = WheelEvent(dx: 0, dy: delta, precise: true, phase: .changed, x: 100, y: 100)
            rt.wheelEvent(event, now: rt.currentTime)
            frames(rt, 1)
            #expect(rt.scrollOffset(forKey: "vp").y == expected)
            #expect(rt.state.reports == ["s0"])
        }
        rt.wheelEnded(now: rt.currentTime)
        frames(rt, 90)
        #expect(rt.scrollOffset(forKey: "vp").y == 200)
        #expect(rt.state.reports == ["s0", "s1"])
    }

    @Test func erasedObserverAndReducedMotionDoNotRebuild() {
        let rt = setup(State(erased: true))
        rt.reducedMotion = true
        frames(rt)
        let before = rt.commitCount
        rt.fling(vy: -400, at: Vec2(100, 100), now: rt.currentTime)
        #expect(rt.scrollOffset(forKey: "vp").y == 200)
        frames(rt, 3)
        #expect(rt.state.reports == ["s0", "s1"])
        #expect(rt.commitCount == before)
    }

    @Test func ordinaryScrollerHasNoSnapState() {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(300, 200)) { _, _ in
            col().key("vp").size(300, 200).scrollY().child(El<Int>().size(300, 1000))
        }
        frames(rt)
        #expect(rt.scrollSnaps.isEmpty)
        rt.update { _, tx in tx.scrollToY("vp", 137) }
        frames(rt)
        #expect(rt.scrollOffset(forKey: "vp").y == 137)
    }

    @Test func keyboardPagingAndChangedItemSizePreserveTheAlignedKey() {
        let rt = setup()
        rt.update { _, tx in tx.focus("vp") }
        frames(rt)
        for (key, expected): (Key, Float) in [(.arrowDown, 200), (.end, 800), (.home, 0)] {
            #expect(rt.keyDown(KeyEvent(key: key), at: rt.currentTime))
            frames(rt)
            #expect(rt.scrollOffset(forKey: "vp").y == expected)
        }
        move(rt, 400)
        rt.update { s, _ in s.sizes = [350, 350, 200, 200, 200] }
        frames(rt)
        #expect(rt.scrollOffset(forKey: "vp").y == 700)
        #expect(rt.state.reports.last == "s2")
    }

    @Test func oversizedItemsAllowFreeReadingAndRetainItAcrossReflow() {
        for align: ScrollSnapAlign in [.start, .center, .end] {
            let rt = setup(State(sizes: [200, 600, 200], alignment: align))
            for (request, expected): (Float, Float) in [(350, 350), (160, 200), (40, 0), (640, 600), (760, 800)] {
                move(rt, request)
                #expect(rt.scrollOffset(forKey: "vp").y == expected)
            }
            move(rt, 550)
            rt.update { s, _ in s.sizes[1] = 500 }
            frames(rt)
            #expect(rt.scrollOffset(forKey: "vp").y == 500)
            #expect(rt.state.reports.last == "s1")
        }
        for rtl in [false, true] {
            let rt = setup(State(type: .xMandatory, horizontal: true, rtl: rtl, sizes: [300, 900, 300]))
            move(rt, 534)
            #expect(rt.scrollOffset(forKey: "vp").x == 534)
            #expect(rt.state.reports == ["s0", "s1"])
        }
    }

    @Test func directionalStopsUseTheLeadingEdgeOfAnOversizedItem() {
        let rt = setup(State(sizes: [200, 600, 200], stop: 1))
        rt.fling(vy: -2300, at: Vec2(100, 100), now: rt.currentTime)
        frames(rt, 90)
        #expect(rt.scrollOffset(forKey: "vp").y == 200)
        rt.fling(vy: -400, at: Vec2(100, 100), now: rt.currentTime)
        frames(rt, 90)
        let projected = 200 + ScrollSnapResolver.flingDistance(400)
        #expect(abs(rt.scrollOffset64(forKey: "vp").y - projected) < 0.001)
        #expect(rt.state.reports == ["s0", "s1"])
        move(rt, 800)
        rt.fling(vy: 2300, at: Vec2(100, 100), now: rt.currentTime)
        frames(rt, 90)
        #expect(rt.scrollOffset(forKey: "vp").y == 600)
    }

    @Test func gridReportsJointAlignmentAndWideItemCoverage() {
        let rt = Runtime<[String?]>(state: [], viewport: Vec2(200, 200)) { _, _ in
            var rows: [El<[String?]>] = []
            for y in 0..<3 {
                var line: El<[String?]> = row().size(600, 200).shrink(0)
                for x in 0..<3 {
                    let cell = El<[String?]>().key("c\(x)\(y)").size(200, 200).shrink(0).scrollSnapAlign(.start)
                    line = line.child(cell)
                }
                rows.append(line)
            }
            return col().key("vp").size(200, 200).scrollXY().scrollSnapType(.bothMandatory)
                .onScrollSnapIf { $0.append($1); return false }
                .children(rows)
        }
        frames(rt)
        #expect(rt.state == ["c00"])
        rt.update { _, tx in tx.scrollToInstant("vp", x: 230, y: 380) }
        frames(rt)
        #expect(rt.scrollOffset(forKey: "vp") == Vec2(200, 400))
        #expect(rt.state == ["c00", "c12"])

        let wide = Runtime<[String?]>(state: [], viewport: Vec2(200, 200)) { _, _ in
            col().key("vp").size(200, 200).scrollXY().scrollSnapType(.bothMandatory)
                .onScrollSnapIf { $0.append($1); return false }
                .child(El<[String?]>().key("large").size(500, 600).scrollSnapAlign(.center))
        }
        frames(wide)
        wide.update { _, tx in tx.scrollToInstant("vp", x: 150, y: 220) }
        frames(wide)
        #expect(wide.scrollOffset(forKey: "vp") == Vec2(150, 220))
        #expect(wide.state == ["large"])
    }

    @Test func crossAxisRejectsOffscreenStopsIncludingTouchingEdges() {
        let port = Interval(0, 200)
        #expect(!port.overlaps(.init(200, 400), at: 0))
        #expect(!port.overlaps(.init(0, 200), at: 200))
        #expect(port.overlaps(.init(99, 99), at: 0))
        #expect(!port.overlaps(.init(200, 200), at: 0))
        #expect(Interval(100, 100).overlaps(.init(100, 200), at: 0))
        for type: ScrollSnapType in [.yMandatory, .yProximity] {
            let rt = Runtime<[String?]>(state: [], viewport: Vec2(200, 200)) { _, _ in
                let primary: El<[String?]> = col().size(200, 600).shrink(0)
                    .children((0..<3).map { i in
                        El<[String?]>().key("a\(i)").size(200, 200).scrollSnapAlignXY(.none, .start)
                    })
                let secondary: El<[String?]> = col().size(200, 600).shrink(0)
                    .children((0..<6).map { i in
                        El<[String?]>().key("b\(i)").size(200, 100).scrollSnapAlignXY(.none, .start)
                            .scrollSnapStop(i == 1 ? .always : .normal)
                    })
                return row().key("vp").size(200, 200).scrollXY().scrollSnapType(type)
                    .onScrollSnapIf { $0.append($1); return false }
                    .children([primary, secondary])
            }
            frames(rt)
            rt.fling(vy: -800, at: Vec2(100, 100), now: rt.currentTime)
            frames(rt, 90)
            #expect(rt.scrollOffset(forKey: "vp").y == 400)
            #expect(rt.state.last == "a2")
            rt.update { _, tx in tx.scrollToInstant("vp", x: 200, y: 0) }
            frames(rt)
            rt.fling(vy: -800, at: Vec2(100, 100), now: rt.currentTime)
            frames(rt, 90)
            #expect(rt.scrollOffset(forKey: "vp").y == 100)
            #expect(rt.state.last == "b1")
        }
    }

    @Test func nestedViewportsDoNotBorrowEachOthersCandidates() {
        let rt = Runtime<[String?]>(state: [], viewport: Vec2(300, 200)) { _, _ in
            var outer: El<[String?]> = row().key("vp").size(300, 200).scrollX().scrollSnapType(.xMandatory)
                .onScrollSnapIf { $0.append($1); return false }
            for page in 0..<3 {
                let inner: El<[String?]> = col().key("page\(page)").size(300, 200).shrink(0).scrollY()
                    .scrollSnapAlign(.start).scrollSnapType(.yMandatory)
                    .children((0..<5).map { i in
                        El<[String?]>().key("p\(page)r\(i)").size(300, 100).scrollSnapAlign(.start)
                    })
                outer = outer.child(inner)
            }
            return outer
        }
        frames(rt)
        rt.update { _, tx in tx.scrollToX("vp", 220) }
        frames(rt)
        #expect(rt.scrollOffset(forKey: "vp").x == 300)
        rt.update { _, tx in tx.scrollToY("page1", 75) }
        frames(rt)
        #expect(rt.scrollOffset(forKey: "page1").y == 100)
        #expect(rt.state == ["page0", "page1"])
    }

    @Test func heldPanAndTrackpadSettleOnlyAfterRelease() {
        let rt = setup()
        rt.touchDown(id: 1, at: Vec2(100, 180), time: 0.1)
        rt.touchMove(id: 1, at: Vec2(100, 50), time: 0.2)
        _ = rt.frame(at: 0.3)
        #expect(rt.scrollOffset(forKey: "vp").y == 130)
        #expect(rt.state.reports == ["s0"])
        rt.touchUp(id: 1, at: Vec2(100, 50), time: 0.5)
        _ = rt.frame(at: 0.51)
        frames(rt, 90)
        #expect(rt.scrollOffset(forKey: "vp").y == 200)
        #expect(rt.state.reports == ["s0", "s1"])
        rt.setTrackpadMomentum(true)
        rt.wheelBegan(now: rt.currentTime)
        rt.wheelEvent(WheelEvent(dx: 0, dy: -125, precise: true, phase: .changed, x: 100, y: 100),
                      now: rt.currentTime + 0.01)
        frames(rt, 16)
        #expect(rt.scrollOffset(forKey: "vp").y == 325)
        rt.wheelEnded(now: rt.currentTime)
        frames(rt, 90)
        #expect(rt.scrollOffset(forKey: "vp").y == 400)
        #expect(rt.state.reports == ["s0", "s1", "s2"])
    }
}
