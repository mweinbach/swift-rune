import Testing
@testable import Rune

/// Same hit order on the reference and native command builders.
@Suite("Stacked pointer targets and focus inheritance")
struct PointerHitStackTests {
    private func paint<S>(_ rt: Runtime<S>, _ native: Bool, at t: Double) {
        if native { _ = rt.renderFrame(at: t) } else { _ = rt.frame(at: t) }
    }

    private func click<S>(_ rt: Runtime<S>, _ p: Vec2, _ native: Bool) {
        let t = rt.currentTime + 0.1
        rt.pointerMove(to: p, at: t)
        rt.pointerDown(at: p, at: t)
        rt.pointerUp(at: p, at: t)
        paint(rt, native, at: t)
    }

    @Test(arguments: [false, true])
    func hitEdgesAreHalfOpenForHoverMoveAndPress(_ native: Bool) {
        let rt = Runtime(state: [String](), viewport: Vec2(200, 200), pixelScale: 1) { _, _ in
            func tile(_ key: String) -> El<[String]> {
                el().key(key).size(40, 20)
                    .onClick { $0.append("press " + key) }
                    .onHover { $0.append("hover " + key) }
                    .onHoverChange { log, inside, _ in if inside { log.append("enter " + key) } }
                    .onPointerMove { log, _, _ in log.append("move " + key) }
            }
            return col().gap(20).child(row().child(tile("a")).child(tile("b"))).child(tile("lone"))
        }
        paint(rt, native, at: 0)
        #expect(rt.element(byKey: "lone")?.rect == [0, 40, 40, 20])
        func events(_ p: Vec2) -> [String] {
            click(rt, p, native)
            let log = Set(rt.state).sorted()
            rt.pointerLeave(at: rt.currentTime)
            paint(rt, native, at: rt.currentTime)
            rt.state = []
            return log
        }
        #expect(events(Vec2(40, 10)) == ["enter b", "hover b", "move b", "press b"])
        #expect(events(Vec2(40, 50)).isEmpty)
        #expect(events(Vec2(20, 60)).isEmpty)
        #expect(events(Vec2(0, 40)) == ["enter lone", "hover lone", "move lone", "press lone"])
    }

    @Test(arguments: [false, true])
    func scrolledChildReceivesTheDisplayedPress(_ native: Bool) throws {
        let rt = Runtime(state: [Int](), viewport: Vec2(200, 200), pixelScale: 1) { _, _ in
            var list: El<[Int]> = col().key("list").wFull()
            for i in 0..<10 {
                list = list.child(el().key("b\(i)").size(200, 40).onClick { $0.append(i) })
            }
            return col().sizeFull().child(col().key("scroll").size(200, 200).scroll().child(list))
        }
        paint(rt, native, at: 0)
        rt.wheelXY(100, 100, dx: 0, dy: -120, at: 0)
        paint(rt, native, at: 1.0 / 120)
        let p = try #require(rt.find("b5"))
        #expect(p.y < 200 && p.y >= 0)
        click(rt, p, native)
        #expect(rt.state == [5])
    }

    private struct Hover {
        var moves: [String] = []
        var hovers: [String] = []
        var parentMoves = 0
        var parentHovers: [Bool] = []
        var delayed: [Bool] = []
    }

    @Test(arguments: [false, true])
    func pinBlocksEarlierSiblingsButKeepsMoveAndHoverForItsAncestors(_ native: Bool) {
        let rt = Runtime(state: Hover(), viewport: Vec2(300, 200), pixelScale: 1) { _, _ in
            func watch(_ key: String) -> El<Hover> {
                el().key(key).onPointerMoveLocal { state, _, _ in state.moves.append(key) }
                    .onHoverChange { state, inside, _ in state.hovers.append(key + (inside ? "+" : "-")) }
            }
            let parent: El<Hover> = el().key("parent").size(300, 100)
                .onPointerMoveLocal { state, _, _ in state.parentMoves += 1 }
                .onHoverChange { state, inside, _ in state.parentHovers.append(inside) }
                .child(watch("canvas").size(300, 100).onClick { _ in })
            let delayed: El<Hover> = el().key("row").size(300, 40).onClick { _ in }
                .hoverDelays(enter: 0.05, leave: 0)
                .onHoverChange { state, inside, _ in state.delayed.append(inside) }
            return col().sizeFull().child(parent).child(delayed)
                .child(watch("card").pin(top: 0, left: 50).size(100, 140).onClick { _ in })
                .child(watch("observer").pin(top: 0, left: 180).size(80, 100))
        }
        paint(rt, native, at: 0)
        func move(_ x: Float, _ y: Float, at now: Double, waiting delay: Double = 0) {
            rt.state.moves.removeAll()
            rt.state.hovers.removeAll()
            rt.pointerMove(to: Vec2(x, y), at: now)
            paint(rt, native, at: now + delay)
        }
        move(20, 20, at: 0.01)
        #expect(rt.state.moves == ["canvas"] && rt.state.hovers == ["canvas+"])
        #expect(rt.state.parentMoves == 1 && rt.state.parentHovers == [true])
        move(80, 20, at: 0.02)
        #expect(rt.state.moves == ["card"] && rt.state.hovers == ["canvas-", "card+"])
        #expect(rt.state.parentMoves == 1 && rt.state.parentHovers == [true, false])
        move(80, 120, at: 0.03, waiting: 0.1)
        #expect(rt.state.delayed.isEmpty)
        move(20, 120, at: 0.14, waiting: 0.06)
        #expect(rt.state.delayed == [true])
        move(200, 20, at: 0.21)
        #expect(rt.state.moves == ["observer"] && rt.state.hovers == ["observer+"])
        #expect(rt.state.parentMoves == 1)
    }

    private struct Form {
        var field = TextEdit("draft")
        var pressed: [String] = []
    }

    @Test(arguments: [false, true])
    func preservedRowsDoNotStealFocusButExplicitChildrenAndTabCan(_ native: Bool) throws {
        var model = Form()
        model.field.focused = true
        let rt = Runtime(state: model, viewport: Vec2(240, 320), pixelScale: 1) { _, _ -> El<Form> in
            let kept: El<Form> = row().key("kept").size(200, 60).p(10)
                .focusable().onKey { _, _, _ in false }.preserveFocusOnPress()
                .onClick { $0.pressed.append("kept") }
                .child(el().key("bare").size(40, 40))
                .child(el().key("child").size(40, 40).onClick { $0.pressed.append("child") })
                .child(el().key("focusable").size(40, 40).focusable())
            let ordinary: El<Form> = row().key("normal").size(200, 60).p(10)
                .focusable().onKey { _, _, _ in false }
                .child(el().key("normal-child").size(40, 40).onClick { _ in })
            let scroll: El<Form> = col().key("scroll").size(200, 60).scroll().focusable()
                .child(el().key("button").size(80, 30).preserveFocusOnPress()
                    .onClick { $0.pressed.append("button") })
            return col().sizeFull().child(textInput(key: "field", \Form.field).size(200, 30))
                .child(kept).child(ordinary).child(scroll)
        }
        paint(rt, native, at: 0)
        func press(_ key: String) throws {
            let p = try #require(rt.find(key))
            click(rt, p, native)
        }
        #expect(rt.focusedKey == "field")
        click(rt, Vec2(5, 35), native)
        #expect(rt.state.pressed == ["kept"] && rt.focusedKey == "field")
        try press("bare")
        #expect(rt.focusedKey == "field")
        try press("child")
        #expect(rt.state.pressed.last == "child" && rt.focusedKey == "field")
        try press("button")
        #expect(rt.state.pressed.last == "button" && rt.state.field.focused)
        #expect(rt.focusedKey == "field")
        try press("focusable")
        #expect(rt.focusedKey == "focusable")
        try press("field")
        #expect(rt.focusedKey == "field")
        _ = rt.keyDown(KeyEvent(key: .tab), at: rt.currentTime)
        paint(rt, native, at: rt.currentTime)
        #expect(rt.focusedKey == "kept")
        try press("field")
        click(rt, Vec2(5, 95), native)
        #expect(rt.focusedKey == "normal")
        try press("field")
        try press("normal-child")
        #expect(rt.focusedKey == "normal")
    }
}

extension PointerHitStackTests {
    private struct ChipState {
        var offset = Live<Vec2>(.zero)
        var alpha = Live<Float>(1)
        var presses = 0
        var enters = 0
        var visible = true
    }

    @Test(arguments: [false, true])
    func nativeOverlayTracksThisFramesClipsLiveOffsetAndOpacity(_ native: Bool) {
        let rt = Runtime(state: ChipState(), viewport: Vec2(100, 100), pixelScale: 2) { state, _ -> El<ChipState> in
            var panel: El<ChipState> = el().size(60, 60).clipSoft(0)
            if state.visible {
                panel = panel.child(el().key("chip").pin(top: 0, left: 30).size(40, 20)
                    .liveOffset(state.offset).liveOpacity(state.alpha).hit()
                    .onClick { $0.presses += 1 }.onHover { $0.enters += 1 })
            }
            return el().sizeFull().child(panel).child(el().size(10, 10).onHover { _ in })
        }
        rt.nativeOverlay = true
        paint(rt, native, at: 0)
        #expect(rt.hitRegions() == [SIMD4(30, 0, 60, 20)])
        let p = Vec2(15, 10)
        rt.pointerMove(to: p, at: 0.01)
        rt.state.offset.set(Vec2(20, 0))
        paint(rt, native, at: 0.02)
        #expect(rt.hitRegions() == [SIMD4(50, 0, 60, 20)])
        rt.state.offset.set(Vec2(-20, 0))
        paint(rt, native, at: 0.03)
        #expect(rt.hitRegions() == [SIMD4(10, 0, 50, 20)])
        rt.pointerDown(at: p, at: 0.04)
        rt.pointerUp(at: p, at: 0.05)
        paint(rt, native, at: 0.06)
        #expect(rt.state.presses == 1)
        #expect(rt.state.enters == 1)
        #expect(!rt.hasPendingInput)
        rt.pointerDown(at: p, at: 0.07)
        rt.pointerUp(at: Vec2(55, 10), at: 0.08)
        paint(rt, native, at: 0.09)
        #expect(rt.state.presses == 1)
        rt.state.alpha.set(0)
        paint(rt, native, at: 0.10)
        #expect(rt.hitRegions().isEmpty)
        rt.state.alpha.set(1)
        rt.update(at: 0.11) { state, _ in state.visible = false }
        paint(rt, native, at: 0.12)
        #expect(rt.hitRegions().isEmpty)
    }

    private struct Window {
        var presses = 0
        var sheet = false
    }

    @Test(arguments: [false, true])
    func resizeTargetsAndWindowDragsYieldToChildControls(_ native: Bool) throws {
        let edges: [(ResizeEdge, Cursor)] = [
            (.north, .resizeNs), (.south, .resizeNs), (.east, .resizeEw), (.west, .resizeEw),
            (.northWest, .resizeNwse), (.southEast, .resizeNwse), (.northEast, .resizeNesw), (.southWest, .resizeNesw),
        ]
        let rt = Runtime(state: Window(), viewport: Vec2(320, 200), pixelScale: 1) { state, _ -> El<Window> in
            var strips: El<Window> = row().key("strips").size(320, 40)
            for (index, pair) in edges.enumerated() {
                strips = strips.child(el().key("edge-\(index)").size(40, 40).windowResize(pair.0))
            }
            let combo: El<Window> = row().key("combo").size(320, 40).windowResize(.east)
                .child(el().key("button").size(60, 40).onClick { $0.presses += 1 })
                .child(el().key("leave").size(60, 40).noWindowDrag())
                .child(el().key("custom-a").size(60, 40).windowResize(.southEast).cursor(.grab))
                .child(el().key("custom-b").size(60, 40).cursor(.crosshair).windowResize(.northWest))
            var root: El<Window> = col().sizeFull().child(strips).child(combo)
                .child(el().key("inert").size(80, 40).windowResize(.south).inert())
                .child(el().key("bar").size(80, 40).windowDrag())
                .child(el().key("control").size(80, 40).windowResize(.west).onClick { $0.presses += 1 })
            if state.sheet { root = root.child(el().key("modal").pin(top: 0, left: 0).size(100, 100).modal()) }
            return root
        }
        rt.setDeferTitlebarDrag(false)
        paint(rt, native, at: 0)
        var t = 0.0
        func press(_ x: Float, _ y: Float, _ cursor: Cursor, _ edge: ResizeEdge?, titlebar: TitlebarAction? = nil) {
            t += 0.01
            let p = Vec2(x, y)
            rt.pointerMove(to: p, at: t)
            #expect(rt.currentCursor() == cursor, "at \(p)")
            rt.pointerDown(at: p, at: t)
            #expect(rt.takeTitlebarAction() == titlebar, "at \(p)")
            #expect(rt.takeResizeAction() == edge, "at \(p)")
            #expect(rt.takeResizeAction() == nil)
            rt.pointerUp(at: p, at: t)
        }
        for (i, (edge, cursor)) in edges.enumerated() {
            for _ in 0..<2 { press(Float(i) * 40 + 20, 20, cursor, edge) }
        }
        press(30, 60, .default, nil)
        paint(rt, native, at: t)
        #expect(rt.state.presses == 1)
        press(90, 60, .default, nil)
        press(150, 60, .grab, .southEast)
        press(210, 60, .crosshair, .northWest)
        press(280, 60, .resizeEw, .east)
        press(40, 100, .default, nil)
        press(40, 140, .default, nil, titlebar: .drag)
        press(20, 20, .resizeNs, .north)
        press(40, 140, .default, nil, titlebar: .drag)
        press(40, 180, .default, nil)
        paint(rt, native, at: t)
        #expect(rt.state.presses == 2)
        typealias Object = [String: Any]
        func find(_ key: String, in tree: Object) -> Object? {
            if tree["key"] as? String == key { return tree }
            for child in tree["children"] as? [Object] ?? [] {
                if let found = find(key, in: child) { return found }
            }
            return nil
        }
        let tree = AccessibilityDump.dictionary(from: rt.accessibilityTree())
        let strip = try #require(find("edge-0", in: tree))
        #expect(strip["role"] as? String == "group")
        #expect(strip["actions"] == nil)
        #expect(find("button", in: tree)?["role"] as? String == "button")
        rt.update(at: t) { state, tx in state.sheet = true; tx.instant() }
        paint(rt, native, at: t)
        press(200, 20, .default, nil)
    }
}
