import Testing
@testable import Rune

@MainActor
@Suite("Directional focus scopes")
struct DirectionalFocusScopeTests {
    private struct State {
        var flag = false
        var pressed: [String] = []
        var value = 5
        var edit = TextEdit("hello")
    }

    private func button(_ name: String) -> El<State> {
        el().size(88, 32).shrink(0).key(name).focusable()
            .onClick { state, _ in state.pressed.append(name) }
    }

    private func press(_ runtime: Runtime<State>, _ key: Key, _ mods: Mods = .none) {
        let now = runtime.currentTime + 0.016
        _ = runtime.keyDown(KeyEvent(key: key, mods: mods), at: now)
        _ = runtime.frame(at: now)
    }

    private func update(_ runtime: Runtime<State>, _ change: (inout State, inout Tx) -> Void) {
        let now = runtime.currentTime + 0.016
        runtime.update(at: now, change)
        _ = runtime.frame(at: now)
    }

    @Test func unfocusedEntryHonoursModifiersAutofocusEligibilityAndAppInterception() {
        let rt = Runtime(state: State(), viewport: Vec2(480, 360)) { state, _ in
            col().sizeFull().gap(12).directionalFocus()
                .child(button("disabled").disabled())
                .child(button("hidden").opacity(0))
                .child(col().inert().child(button("inert")))
                .child(col().disabled().child(button("disabled-ancestor")))
                .child(button("zero").size(0, 0))
                .child(row().gap(12).child(button("first"))
                    .child(button("hero").autofocus(state.flag)).child(button("last")))
        }
        _ = rt.frame(at: 0)
        #expect(rt.focusedKey == nil)
        press(rt, .arrowDown, Mods(shift: true))
        press(rt, .arrowRight, Mods(ctrl: true))
        #expect(rt.focusedKey == nil)
        press(rt, .arrowDown)
        #expect(rt.focusedKey == "first")
        #expect(rt.focusVisible)
        for key in [Key.arrowUp, .arrowLeft] {
            update(rt) { _, tx in tx.blur() }
            #expect(rt.focusedKey == nil)
            press(rt, key)
            #expect(rt.focusedKey == "last")
            #expect(rt.focusVisible)
        }
        update(rt) { state, tx in state.flag = true; tx.blur() }
        #expect(rt.focusedKey == nil)
        press(rt, .arrowRight)
        #expect(rt.focusedKey == "hero")
        rt.globalOnKey = { state, event, _ in
            guard event.key == .arrowDown else { return false }
            state.pressed.append("app")
            return true
        }
        update(rt) { _, tx in tx.blur() }
        press(rt, .arrowDown)
        #expect(rt.state.pressed == ["app"])
        #expect(rt.focusedKey == nil)
        press(rt, .arrowRight)
        #expect(rt.focusedKey == "hero")
    }

    @Test func scopedModalStopsBackgroundEntryAndReceivesItsOwnArrows() {
        let rt = Runtime(state: State(), viewport: Vec2(360, 280)) { state, _ in
            col().key("host").size(320, 240).gap(12).directionalFocus()
                .child(button("background"))
                .child(col().key("modal").absolute(x: 0, y: 80).size(260, 120).gap(8)
                    .modal(true).modalScope("host").directionalFocus(state.flag)
                    .child(button("m-first")).child(button("m-last")))
        }
        _ = rt.frame(at: 0)
        update(rt) { _, tx in tx.blur() }
        #expect(rt.focusedKey == nil)
        press(rt, .arrowDown)
        #expect(rt.focusedKey == nil)
        update(rt) { state, tx in state.flag = true; tx.blur() }
        #expect(rt.focusedKey == nil)
        press(rt, .arrowUp)
        #expect(rt.focusedKey == "m-last")
        press(rt, .arrowUp)
        press(rt, .arrowUp)
        #expect(rt.focusedKey == "m-first")
    }

    @Test func nestedScopeSearchesInsideFirstThenBubblesAndRespectsModalBoundaries() {
        let rt = Runtime(state: State(), viewport: Vec2(400, 320)) { state, _ in
            var root = col().key("outer").size(320, 260).gap(12).directionalFocus()
                .child(button("outer-top"))
                .child(col().key("inner").gap(12).directionalFocus()
                    .child(row().gap(20).child(button("in-a")).child(button("in-b"))))
            if state.flag {
                root = root.child(col().key("modal").absolute(x: 0, y: 120).size(240, 120).gap(12)
                    .modal(true).directionalFocus()
                    .child(row().gap(20).child(button("m-left")).child(button("m-right"))))
            }
            return root
        }
        _ = rt.frame(at: 0)
        update(rt) { _, tx in tx.focus("in-a") }
        press(rt, .arrowRight)
        #expect(rt.focusedKey == "in-b")
        press(rt, .arrowUp)
        #expect(rt.focusedKey == "outer-top")
        press(rt, .arrowDown)
        #expect(rt.focusedKey == "in-a")
        update(rt) { state, tx in state.flag = true; tx.focus("m-left") }
        press(rt, .arrowRight)
        #expect(rt.focusedKey == "m-right")
        press(rt, .arrowUp)
        #expect(rt.focusedKey == "m-right")
    }

    @Test func plainArrowsStayUnfocusedAndFocusedScopeEntersFirstOrLast() {
        let rt = Runtime(state: State(), viewport: Vec2(320, 240)) { state, _ in
            col().sizeFull().key("dlg").focusable().gap(12).directionalFocus(state.flag)
                .child(row().gap(12).child(button("tl")).child(button("tr")))
                .child(row().gap(12).child(button("bl")).child(button("br")))
        }
        _ = rt.frame(at: 0)
        for key in [Key.arrowUp, .arrowDown, .arrowLeft, .arrowRight] {
            press(rt, key)
            #expect(rt.focusedKey == nil)
        }
        update(rt) { state, tx in state.flag = true; tx.focus("dlg") }
        press(rt, .arrowDown)
        #expect(rt.focusedKey == "tl")
        press(rt, .arrowRight)
        #expect(rt.focusedKey == "tr")
        press(rt, .arrowRight)
        #expect(rt.focusedKey == "tr")
        press(rt, .tab)
        #expect(rt.focusedKey == "bl")
        press(rt, .tab, Mods(shift: true))
        #expect(rt.focusedKey == "tr")
        update(rt) { _, tx in tx.focus("dlg") }
        press(rt, .arrowUp)
        #expect(rt.focusedKey == "br")
    }

    @Test func horizontalShelfRevealsOffscreenCardAndActivatesIt() throws {
        let rt = Runtime(state: State(), viewport: Vec2(300, 120)) { _, cx in
            cx.pressOnReturn()
            return row().key("shelf").size(240, 60).gap(12).scrollX().directionalFocus()
                .children((0..<5).map { button("card-\($0)").size(100, 40) })
        }
        _ = rt.frame(at: 0)
        for item in 0..<5 {
            press(rt, .arrowRight)
            #expect(rt.focusedKey == "card-\(item)")
        }
        let shelf = try #require(rt.flatNodes.first { $0.key == "shelf" })
        #expect((rt.scrollOffsets[shelf.path]?.x ?? 0) > 100)
        press(rt, .enter)
        #expect(rt.state.pressed == ["card-4"])
    }

    @Test func arrowHandlersAndFocusGroupsOnlyConsumeApplicableKeys() {
        let rt = Runtime(state: State(), viewport: Vec2(400, 240)) { _, _ in
            col().sizeFull().gap(12).directionalFocus()
                .child(row().gap(20)
                    .child(textInput(key: "field", \State.edit).size(88, 32))
                    .child(button("beside-field")))
                .child(row().gap(20)
                    .child(button("stepper").onStep { state, delta, _ in state.value += delta })
                    .child(button("beside-stepper")))
                .child(row().gap(20)
                    .child(button("intercept").onKey { state, event, _ in
                        guard event.key == .arrowRight else { return false }
                        state.pressed.append("intercept")
                        return true
                    })
                    .child(button("beside-custom")))
        }
        _ = rt.frame(at: 0)
        for key in ["field", "stepper", "intercept"] {
            update(rt) { _, tx in tx.focus(key) }
            press(rt, .arrowRight)
            #expect(rt.focusedKey == key)
        }
        #expect(rt.state.value == 6)
        #expect(rt.state.pressed == ["intercept"])

        let list = Runtime(state: State(), viewport: Vec2(400, 200)) { _, _ in
            row().size(320, 160).gap(20).directionalFocus()
                .child(col().key("list").role(.listbox).gap(8).focusGroup()
                    .child(button("item-0")).child(button("item-1")))
                .child(col().gap(8).child(button("action-0")).child(button("action-1")))
        }
        _ = list.frame(at: 0)
        update(list) { _, tx in tx.focus("item-0") }
        for (key, target) in [(Key.arrowDown, "item-1"), (.arrowRight, "action-1"),
                              (.arrowUp, "action-0"), (.arrowLeft, "item-0")] {
            press(list, key)
            #expect(list.focusedKey == target)
        }
    }

    @Test func verticalScrollRevealsEachRowIncludingTheLast() throws {
        let rt = Runtime(state: State(), viewport: Vec2(300, 120)) { _, _ in
            col().key("scroller").size(240, 80).gap(12).scroll(ScrollSpec(stickBottom: false))
                .directionalFocus().children((0..<6).map { button("row-\($0)") })
        }
        _ = rt.frame(at: 0)
        update(rt) { _, tx in tx.focus("row-0") }
        for index in 1..<6 {
            press(rt, .arrowDown)
            #expect(rt.focusedKey == "row-\(index)")
        }
        press(rt, .arrowDown)
        #expect(rt.focusedKey == "row-5")
        let scroller = try #require(rt.flatNodes.first { $0.key == "scroller" })
        #expect((rt.scrollOffsets[scroller.path]?.y ?? 0) > 100)
    }

    @Test func memoizedGridsStayNavigableWithinTheirOwnScopes() {
        let rt = Runtime(state: State(), viewport: Vec2(400, 360)) { state, _ in
            let grid: El<State> = memo("grid", deps: 0) {
                col().key("dlg").size(260, 120).gap(12).directionalFocus()
                    .child(row().gap(20).child(button("tl")).child(button("tr")))
                    .child(row().gap(20).child(button("bl")).child(button("br")))
            }
            let children = col().key("outer-grid").size(260, 120).gap(12).directionalFocus()
                .child(memo("row0", deps: 0) {
                    row().gap(20).child(button("m-tl")).child(button("m-tr"))
                })
                .child(memo("row1", deps: 0) {
                    row().gap(20).child(button("m-bl")).child(button("m-br"))
                })
            return col().sizeFull().gap(16)
                .child(el().key("tick-\(state.value)").size(10, 10).focusable())
                .child(grid).child(children)
        }
        _ = rt.frame(at: 0)
        update(rt) { state, _ in state.value += 1 }
        update(rt) { _, tx in tx.focus("br") }
        press(rt, .arrowUp)
        #expect(rt.focusedKey == "tr")
        press(rt, .arrowLeft)
        #expect(rt.focusedKey == "tl")
        press(rt, .arrowUp)
        #expect(rt.focusedKey == "tl")
        update(rt) { _, tx in tx.focus("m-tl") }
        press(rt, .arrowDown)
        #expect(rt.focusedKey == "m-bl")
        press(rt, .arrowRight)
        #expect(rt.focusedKey == "m-br")
    }

    @Test func skipsUnreachableControlsAndDisabledAncestorsInBothDirections() {
        let rt = Runtime(state: State(), viewport: Vec2(500, 320)) { _, _ in
            col().size(480, 260).gap(12).directionalFocus()
                .child(row().gap(12).child(button("start"))
                    .child(button("disabled").disabled())
                    .child(button("opt-out").focusable(false))
                    .child(button("far-right")))
                .child(row().gap(12).child(button("hidden").opacity(0)).child(button("zero").size(0, 0)))
                .child(col().disabled().child(button("ancestor-disabled")))
                .child(row().gap(12).child(button("bottom")))
        }
        _ = rt.frame(at: 0)
        update(rt) { _, tx in tx.focus("start") }
        press(rt, .arrowRight)
        #expect(rt.focusedKey == "far-right")
        press(rt, .arrowLeft)
        #expect(rt.focusedKey == "start")
        press(rt, .arrowDown)
        #expect(rt.focusedKey == "bottom")
    }

    @Test func geometryFavoursAlignedNonOverlappingRows() throws {
        let source: [Float] = [100, 0, 200, 40]
        let aligned = try #require(DirectionalFocusGeometry.candidateScore(
            origin: source, candidate: [100, 60, 200, 100], direction: .down))
        let shifted = try #require(DirectionalFocusGeometry.candidateScore(
            origin: source, candidate: [130, 60, 230, 100], direction: .down))
        #expect(aligned.primary < shifted.primary)
        #expect(DirectionalFocusGeometry.candidateScore(
            origin: source, candidate: [220, 4, 320, 44], direction: .down) == nil)
    }
}
