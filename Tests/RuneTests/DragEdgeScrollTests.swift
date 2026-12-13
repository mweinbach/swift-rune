import Testing
@testable import Rune

@Suite("Scrolling during held drags", .serialized)
struct DragEdgeScrollTests {
    struct State {
        var count = 20
        var config: DragAutoScroll?
        var pointer = false
        var sticky = false
        var virtual = false
        var hovered: [Int] = []
        var pointerMoves: [Vec2] = []
        var dropped: Int?
        var ended: PayloadDragOutcome?
    }

    private func frames<T>(_ rt: Runtime<T>, _ count: Int = 1) {
        for _ in 0..<count { _ = rt.frame(at: rt.currentTime + 1.0 / 60) }
    }

    private func setup(_ initial: State = State()) -> Runtime<State> {
        let rt = Runtime<State>(state: initial, viewport: Vec2(300, 240), pixelScale: 1) { s, _ in
            var source = El<State>().key("source").size(80, 240)
            if s.pointer {
                source = source.onDrag { state, event, tx in
                    if event.phase == .move { state.pointerMoves.append(event.window) }
                    tx.liveOnly()
                }
            } else {
                source = source.dragPayload(7).onPayloadDragEnd { state, end, _ in state.ended = end }
            }
            func cell(_ i: Int) -> El<State> {
                El<State>().key("r\(i)").wFull().h(40).shrink(0)
                    .onPayloadHover { state, event, tx in
                        if event.entered() { state.hovered.append(i) }
                        tx.liveOnly()
                    }
                    .onPayloadDropAs(Int.self) { state, value, _, _ in
                        if value == 7 { state.dropped = i }
                    }
            }
            var list: El<State> = col().key("list").wFull()
            if s.virtual {
                list = list.growth().instantChanges().virtualOverscan(0)
                    .virtualRows(count: s.count, estimatedRowHeight: 40,
                                 key: { _, i in "r\(i)" }) { _, i in cell(i) }
            } else {
                list = list.children((0..<s.count).map(cell))
            }
            var scroll: El<State> = col().key("scroll").size(220, 240).scrollY(stickBottom: s.sticky).child(list)
            if let config = s.config { scroll.setScrollDragAutoScroll(config) }
            return row().size(300, 240).children([source, scroll])
        }
        frames(rt, 3)
        return rt
    }

    private func start(_ rt: Runtime<State>, y: Float = 234) {
        rt.pointerDown(at: Vec2(40, 40), at: rt.currentTime)
        frames(rt)
        rt.pointerMove(to: Vec2(180, y), at: rt.currentTime)
        frames(rt)
        if !rt.state.pointer { #expect(rt.isAppDragging()) }
    }

    private func release(_ rt: Runtime<State>, y: Float = 234) {
        rt.pointerUp(at: Vec2(180, y), at: rt.currentTime)
        frames(rt, 2)
        #expect(!rt.isAppDragging())
        #expect(!rt.dragEdgeScrollActive)
    }

    @Test func payloadFollowsRowsToTheEndForPlainAndVirtualLists() {
        for virtual in [false, true] {
            let rt = setup(State(virtual: virtual))
            start(rt)
            var previous: Double = 0
            for _ in 0..<150 {
                frames(rt)
                let y = rt.scrollOffset64(forKey: "scroll").y
                #expect(y >= previous && y <= 560.001)
                previous = y
                if !rt.dragEdge.running { break }
            }
            frames(rt, 3)
            #expect(abs(previous - 560) < 0.001)
            #expect(rt.dragEdgeScrollActive)
            #expect(!rt.dragEdge.running)
            #expect(rt.nextWakeDeadline == nil)
            #expect(rt.state.hovered.count >= 10)
            #expect(rt.appDragHovered() == "r19")
            release(rt)
            #expect(rt.state.dropped == 19)
            #expect(rt.state.ended == .dropped)
        }
    }

    @Test func topEdgeScrollsAwayFromBottomPin() {
        let rt = setup(State(sticky: true))
        #expect(rt.scrollOffset64(forKey: "scroll").y == 560)
        start(rt, y: 6)
        frames(rt, 75)
        #expect(rt.scrollOffset64(forKey: "scroll").y == 0)
        #expect(rt.appDragHovered() == "r0")
        #expect(rt.scrollPinned(forKey: "scroll") == false)
        release(rt, y: 6)
    }

    @Test(arguments: [false, true])
    func aPanicStopsTheCurrentDragWithoutDeliveringIntoTheFallback(_ pointer: Bool) {
        let rt = setup(State(config: DragAutoScroll().onPointerDrag(), pointer: pointer))
        rt.recoverPanics(true)
        start(rt)
        #expect(rt.dragEdgeScrollActive)
        #expect(rt.primaryPointerHeld)
        let moves = rt.state.pointerMoves
        rt.update { _, tx in
            tx.reportPanic("replace the failing tree")
        }
        #expect(rt.isPanicked && !rt.dragEdgeScrollActive)
        #expect(!rt.primaryPointerHeld && !rt.isAppDragging())
        #expect(rt.pressedPath == nil && rt.activeDrag == nil)
        frames(rt, 2)
        #expect(rt.state.pointerMoves == moves)
        #expect(rt.state.ended == nil && rt.state.dropped == nil)
    }

    @Test func disabledZoneOutsideWindowAndEscapeStopThePump() {
        let disabled = setup(State(config: .disabled))
        start(disabled)
        frames(disabled, 10)
        #expect(!disabled.dragEdgeScrollActive)
        #expect(disabled.scrollOffset64(forKey: "scroll").y == 0)
        release(disabled)

        let rt = setup(State(config: DragAutoScroll(edgeZone: 40, maxSpeed: 120).minSpeed(120)))
        start(rt)
        frames(rt, 5)
        #expect(abs(rt.scrollOffset(forKey: "scroll").y - 12) < 0.01)
        rt.pointerMove(to: Vec2(180, 120), at: rt.currentTime)
        #expect(!rt.dragEdgeScrollActive)
        let previous = rt.scrollOffset64(forKey: "scroll")
        frames(rt, 5)
        #expect(rt.scrollOffset64(forKey: "scroll") == previous)
        rt.pointerMove(to: Vec2(180, 230), at: rt.currentTime)
        #expect(rt.dragEdge.running)
        rt.pointerLeave(at: rt.currentTime)
        #expect(!rt.dragEdgeScrollActive)
        rt.pointerMove(to: Vec2(180, 230), at: rt.currentTime)
        frames(rt)
        _ = rt.keyDown(KeyEvent(key: .escape), at: rt.currentTime)
        frames(rt, 2)
        #expect(!rt.dragEdgeScrollActive)
        #expect(!rt.isAppDragging())
        #expect(rt.state.ended == .escaped)
    }

    @Test func ordinaryPointerDragRequiresOptInAndReceivesStationaryMoves() {
        for enabled in [false, true] {
            let config: DragAutoScroll? = enabled ? DragAutoScroll().onPointerDrag() : nil
            let rt = setup(State(config: config, pointer: true))
            start(rt)
            frames(rt, 8)
            if enabled {
                #expect(rt.scrollOffset(forKey: "scroll").y > 80)
                #expect(rt.state.pointerMoves.count >= 8)
            } else {
                #expect(rt.scrollOffset(forKey: "scroll").y == 0)
                #expect(rt.state.pointerMoves.count == 1)
            }
            #expect(rt.state.pointerMoves.allSatisfy { $0 == Vec2(180, 234) })
            release(rt)
        }
    }

    @Test func parkedPumpWakesWhenMoreRowsArrive() {
        let rt = setup(State(count: 9))
        start(rt)
        frames(rt, 16)
        #expect(rt.scrollOffset(forKey: "scroll").y == 120)
        #expect(!rt.dragEdge.running)
        rt.update { s, tx in
            s.count = 14
            tx.instant()
        }
        frames(rt)
        #expect(rt.dragEdge.running)
        frames(rt, 24)
        #expect(rt.scrollOffset(forKey: "scroll").y == 320)
        #expect(rt.appDragHovered() == "r13")
        release(rt)
    }

    @Test func dragInAnotherWindowStopsOnRemoteRelease() {
        let source = setup()
        let destination = setup()
        source.pointerDown(at: Vec2(40, 40), at: source.currentTime)
        frames(source)
        source.pointerMove(to: Vec2(180, 100), at: source.currentTime)
        frames(source)
        source.pointerLeave(at: source.currentTime)
        destination.pointerMove(to: Vec2(180, 234), at: destination.currentTime)
        frames(destination, 8)
        #expect(destination.scrollOffset(forKey: "scroll").y > 60)
        _ = source.keyDown(KeyEvent(key: .escape), at: source.currentTime)
        frames(source)
        let offset = destination.scrollOffset(forKey: "scroll")
        frames(destination, 5)
        #expect(!destination.dragEdgeScrollActive)
        #expect(destination.scrollOffset(forKey: "scroll") == offset)
        #expect(destination.appDragHovered() == nil)
    }

    @Test func horizontalPayloadFollowsLogicalDirectionAndRefreshesHover() {
        for rtl in [false, true] {
            let rt = Runtime<Int?>(state: nil, viewport: Vec2(300, 180)) { _, _ in
                let source = El<Int?>().key("source").size(300, 60).dragPayload(7)
                let items = (0..<10).map { (index: Int) in
                    El<Int?>().key("c\(index)").size(60, 120).shrink(0)
                        .onPayloadDropAs(Int.self) { state, _, _, _ in state = index }
                }
                let strip: El<Int?> = row().key("strip").size(300, 120).dir(rtl ? .rtl : .ltr)
                    .scrollX().children(items)
                return col().size(300, 180).children([source, strip])
            }
            frames(rt)
            rt.pointerDown(at: Vec2(20, 20), at: rt.currentTime)
            frames(rt)
            rt.pointerMove(to: Vec2(rtl ? 8 : 292, 120), at: rt.currentTime)
            frames(rt, 40)
            #expect(rt.scrollOffset64(forKey: "strip").x == 300)
            #expect(rt.appDragHovered() == "c9")
            let leading = Vec2(rtl ? 292 : 8, 120)
            rt.pointerMove(to: leading, at: rt.currentTime)
            frames(rt, 40)
            #expect(rt.scrollOffset64(forKey: "strip").x == 0)
            #expect(rt.appDragHovered() == "c0")
            rt.pointerUp(at: leading, at: rt.currentTime)
            frames(rt)
            #expect(rt.state == 0)
        }
    }

    @Test func cornerDriveMovesAxesIndependentlyAndDefersSnapUntilRelease() {
        let rt = Runtime<[String?]>(state: [], viewport: Vec2(300, 240)) { _, _ in
            let source = El<[String?]>().key("source").size(80, 240).dragPayload(7)
            let viewport: El<[String?]> = col().key("scroll").size(220, 240).scrollXY()
                .scrollSnapType(.yMandatory)
                .onScrollSnapIf { $0.append($1); return false }
                .children((0..<4).map { index in
                    El<[String?]>().key("row\(index)").size(310, 240).shrink(0).scrollSnapAlign(.start)
                })
            return row().size(300, 240).children([source, viewport])
        }
        frames(rt)
        rt.pointerDown(at: Vec2(20, 20), at: rt.currentTime)
        frames(rt)
        let corner = Vec2(294, 234)
        rt.pointerMove(to: corner, at: rt.currentTime)
        frames(rt, 12)
        let offset = rt.scrollOffset64(forKey: "scroll")
        #expect(offset.x == 90)
        #expect(offset.y > 120 && offset.y < 200)
        #expect(rt.state == ["row0"])
        rt.pointerUp(at: corner, at: rt.currentTime)
        frames(rt, 70)
        #expect(rt.scrollOffset64(forKey: "scroll") == SIMD2(90, 240))
        #expect(rt.state == ["row0", "row1"])
    }
}
