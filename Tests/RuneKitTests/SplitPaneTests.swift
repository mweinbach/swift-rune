import Foundation
import Testing
@testable import Rune
@testable import RuneKit

@Suite("SplitPane and SplitAxis (#2834 / #2925)")
@MainActor
struct SplitPaneTests {
    // MARK: - Unit Tests (`crates/rune-kit/src/shell/split_pane_tests.rs`)

    @Test("ratio bounds and clamping respect per-side minimums")
    func ratioBoundsAndClampingRespectPerSideMinimums() {
        let (lo, hi) = splitRatioBounds(available: 600.0, minFirst: 120.0, minSecond: 150.0)
        #expect(abs(lo - 0.2) < 1e-6)
        #expect(abs(hi - 0.75) < 1e-6)
        #expect(abs(splitClampRatio(0.05, available: 600.0, minFirst: 120.0, minSecond: 150.0) - 0.2) < 1e-6)
        #expect(abs(splitClampRatio(0.95, available: 600.0, minFirst: 120.0, minSecond: 150.0) - 0.75) < 1e-6)
        #expect(abs(splitClampRatio(0.5, available: 600.0, minFirst: 120.0, minSecond: 150.0) - 0.5) < 1e-6)
    }

    @Test("ratio bounds degrade proportionally when minimums exceed container")
    func ratioBoundsDegradeProportionallyWhenMinimumsExceedContainer() {
        let (lo, hi) = splitRatioBounds(available: 200.0, minFirst: 120.0, minSecond: 180.0)
        #expect(abs(lo - 0.4) < 1e-6)
        #expect(abs(hi - 0.4) < 1e-6)
        #expect(abs(splitClampRatio(0.1, available: 200.0, minFirst: 120.0, minSecond: 180.0) - 0.4) < 1e-6)
        #expect(abs(splitClampRatio(0.9, available: 200.0, minFirst: 120.0, minSecond: 180.0) - 0.4) < 1e-6)
    }

    @Test("ratio bounds handle zero and non-finite inputs")
    func ratioBoundsHandleZeroAndNonFiniteInputs() {
        #expect(splitRatioBounds(available: 0.0, minFirst: 120.0, minSecond: 120.0) == (0.0, 1.0))
        #expect(splitRatioBounds(available: .nan, minFirst: 120.0, minSecond: 120.0) == (0.0, 1.0))
        #expect(splitClampRatio(.nan, available: 600.0, minFirst: 0.0, minSecond: 0.0) == 0.5)
        #expect(splitClampRatio(0.3, available: 600.0, minFirst: .nan, minSecond: -10.0) == 0.3)
    }

    @Test("split drag recovers from lost release on unheard pointer moves")
    func splitDragRecoversFromLostReleaseOnUnheardPointerMoves() {
        let rtId: UInt64 = 99_999_001
        let outer = splitPaneKept(runtimeId: rtId, path: "/outer", axis: .horizontal)
        let inner = splitPaneKept(runtimeId: rtId, path: "/outer/split-panes/split-second/inner", axis: .vertical)
        #expect(!outer.isDragging && !inner.isDragging)
        #expect(splitPaneActiveDrag(runtimeId: rtId) == nil)

        inner.press(SplitDragStart(ratio: 0.5, available: 400.0), at: Vec2(350.0, 200.0))
        #expect(inner.isDragging)
        #expect(splitPaneActiveDrag(runtimeId: rtId)?.axis == .vertical)

        // Normal drag: observer and drag hear the same point.
        #expect(!splitPanePointerAll(runtimeId: rtId, at: Vec2(350.0, 220.0)))
        #expect(inner.moved(to: Vec2(350.0, 220.0)) != nil)
        #expect(inner.isDragging)

        // Lost release: pointer moves to two distinct points that Drag::Move never hears.
        #expect(!splitPanePointerAll(runtimeId: rtId, at: Vec2(100.0, 100.0)), "first unheard move waits for drag")
        #expect(inner.isDragging)
        #expect(splitPanePointerAll(runtimeId: rtId, at: Vec2(110.0, 105.0)), "second unheard move releases stale grip")
        #expect(!inner.isDragging)
        #expect(splitPaneActiveDrag(runtimeId: rtId) == nil)
    }

    @Test("path_contains matches self and descendants only")
    func pathContainsMatchesSelfAndDescendantsOnly() {
        #expect(splitPanePathContains(ancestor: "/a/b", target: "/a/b"))
        #expect(splitPanePathContains(ancestor: "/a/b", target: "/a/b/c"))
        #expect(!splitPanePathContains(ancestor: "/a/b", target: "/a/b2"))
        #expect(!splitPanePathContains(ancestor: "/a/b", target: "/a"))
    }

    // MARK: - Integration Tests (`crates/rune-kit/tests/integration/shell_split_pane.rs`)

    private struct AppState {
        var outer: Float = 0.4
        var inner: Float = 0.5
        var showInner: Bool = true
        var tabStop: Bool = false
        var rtl: Bool = false
        var outerResets: Int = 0
        var innerResets: Int = 0
        var paneAMoves: Int = 0
        var paneBMoves: Int = 0
        var paneCMoves: Int = 0
    }

    private static func appView(_ s: AppState, _ cx: inout Cx<AppState>) -> El<AppState> {
        let k = Kit.neutral(dark: true)
        let paneA: El<AppState> = el()
            .key("pane-a")
            .hit()
            .cursor(.pointer)
            .bg(.transparent)
            .onPointerMoveLocal { state, _, tx in
                state.paneAMoves += 1
                tx.liveOnly()
            }
        let right: El<AppState>
        if s.showInner {
            let paneB: El<AppState> = el()
                .key("pane-b")
                .hit()
                .cursor(.pointer)
                .bg(.transparent)
                .onPointerMoveLocal { state, _, tx in
                    state.paneBMoves += 1
                    tx.liveOnly()
                }
            let paneC: El<AppState> = el()
                .key("pane-c")
                .hit()
                .cursor(.pointer)
                .bg(.transparent)
                .onPointerMoveLocal { state, _, tx in
                    state.paneCMoves += 1
                    tx.liveOnly()
                }
            right = SplitPane<AppState>.vertical(s.inner, paneB, paneC)
                .key("inner-split")
                .minSizes(80.0, 90.0)
                .label("Resize top and bottom panes")
                .tabStop(s.tabStop)
                .step(0.05, 0.20)
                .onChange { state, r in state.inner = r }
                .onDoublePress { state in
                    state.innerResets += 1
                    state.inner = 0.62
                }
                .build(k)
        } else {
            right = el().key("pane-right-solo").hit().bg(.transparent)
        }

        let root = SplitPane<AppState>(.horizontal, s.outer, paneA, right)
            .key("outer-split")
            .minSizes(120.0, 150.0)
            .label("Resize left and right panes")
            .tabStop(s.tabStop)
            .step(0.05, 0.20)
            .onChange { state, r in state.outer = r }
            .onDoublePress { state in
                state.outerResets += 1
                state.outer = 0.38
            }
            .build(k)

        return s.rtl ? root.dir(.rtl) : root
    }

    private func mount(_ state: AppState = AppState()) -> Runtime<AppState> {
        let rt = Runtime<AppState>(
            state: state,
            viewport: Vec2(601.0, 401.0),
            pixelScale: 1.0,
            systemDark: true,
            view: Self.appView
        )
        rt.frame(at: 0.0)
        return rt
    }

    private func findInfo(_ rt: Runtime<AppState>, _ key: String) throws -> ElementInfo {
        try #require(rt.elements().first { !$0.exiting && $0.key == key }, "missing element \(key)")
    }

    private func findA11y(_ node: [String: Any], key: String) -> [String: Any]? {
        if let k = node["key"] as? String, k == key {
            return node
        }
        if let children = node["children"] as? [[String: Any]] {
            for child in children {
                if let found = findA11y(child, key: key) {
                    return found
                }
            }
        }
        return nil
    }

    private func pressKey(_ rt: Runtime<AppState>, _ key: Key, shift: Bool = false, clock: inout Double) {
        clock += 1.0 / 60.0
        _ = rt.keyDown(KeyEvent(key: key, mods: Mods(shift: shift)), at: clock)
        clock += 1.0 / 60.0
        rt.frame(at: clock)
    }

    @Test("nested horizontal and vertical splits lay out and set cursors")
    func nestedHorizontalAndVerticalSplitsLayOutAndSetCursors() throws {
        let rt = mount()

        let a = try findInfo(rt, "pane-a").rect
        let b = try findInfo(rt, "pane-b").rect
        let c = try findInfo(rt, "pane-c").rect

        // 601 px total minus 1 px divider = 600 px available: 0.4 * 600 = 240, 0.6 * 600 = 360.
        #expect(abs(a[2] - 240.0) < 0.5)
        #expect(abs(a[3] - 401.0) < 0.5)
        // Inner right split is 360 x 401; minus 1 px horizontal divider = 400 px: 200 / 200.
        #expect(abs(b[0] - 241.0) < 0.5)
        #expect(abs(b[2] - 360.0) < 0.5)
        #expect(abs(b[3] - 200.0) < 0.5)
        #expect(abs(c[1] - 201.0) < 0.5)
        #expect(abs(c[3] - 200.0) < 0.5)

        // Hovering each divider handle reports the axis-specific resize cursor.
        let o = try #require(rt.find("outer-split-handle"))
        rt.pointerMove(to: o, at: 0.01)
        rt.frame(at: 0.01)
        #expect(rt.currentCursor() == .resizeEw)

        let i = try #require(rt.find("inner-split-handle"))
        rt.pointerMove(to: i, at: 0.02)
        rt.frame(at: 0.02)
        #expect(rt.currentCursor() == .resizeNs)
    }

    @Test("dragging dividers updates ratios and clamps to per-side minimums")
    func draggingDividersUpdatesRatiosAndClampsToPerSideMinimums() throws {
        let rt = mount()
        var t = 0.0

        // Drag outer horizontal handle +60 pt right (240 -> 300 out of 600 = 0.5).
        let o = try #require(rt.find("outer-split-handle"))
        t += 0.01; rt.pointerDown(at: o, at: t); rt.frame(at: t)
        t += 0.01; rt.pointerMove(to: Vec2(o.x + 60.0, o.y), at: t); rt.frame(at: t)
        #expect(abs(rt.state.outer - 0.5) < 1e-3)

        // Push past right min_second (150 pt out of 600 -> max ratio 0.75).
        t += 0.01; rt.pointerMove(to: Vec2(o.x + 500.0, o.y), at: t); rt.frame(at: t)
        #expect(abs(rt.state.outer - 0.75) < 1e-3)
        #expect(abs(try findInfo(rt, "pane-b").rect[2] - 150.0) < 0.5)

        // Push past left min_first (120 pt out of 600 -> min ratio 0.20).
        t += 0.01; rt.pointerMove(to: Vec2(o.x - 500.0, o.y), at: t); rt.frame(at: t)
        #expect(abs(rt.state.outer - 0.20) < 1e-3)
        #expect(abs(try findInfo(rt, "pane-a").rect[2] - 120.0) < 0.5)
        t += 0.01; rt.pointerUp(at: Vec2(o.x - 500.0, o.y), at: t); rt.frame(at: t)

        // Drag inner vertical handle down past min_second (90 pt out of 400 -> max ratio 0.775)
        // and up past min_first (80 pt out of 400 -> min ratio 0.20).
        let i = try #require(rt.find("inner-split-handle"))
        t += 0.01; rt.pointerDown(at: i, at: t); rt.frame(at: t)
        t += 0.01; rt.pointerMove(to: Vec2(i.x, i.y + 300.0), at: t); rt.frame(at: t)
        #expect(abs(rt.state.inner - 0.775) < 1e-3)
        #expect(abs(try findInfo(rt, "pane-c").rect[3] - 90.0) < 0.5)

        t += 0.01; rt.pointerMove(to: Vec2(i.x, i.y - 300.0), at: t); rt.frame(at: t)
        #expect(abs(rt.state.inner - 0.20) < 1e-3)
        #expect(abs(try findInfo(rt, "pane-b").rect[3] - 80.0) < 0.5)
        t += 0.01; rt.pointerUp(at: Vec2(i.x, i.y - 300.0), at: t); rt.frame(at: t)
    }

    @Test("pointer moves during divider drag never leak into sibling panes")
    func pointerMovesDuringDividerDragNeverLeakIntoSiblingPanes() throws {
        let rt = mount()
        var t = 0.0

        // At rest, moving over pane A reaches its on_pointer_move_local handler.
        let a = try #require(rt.find("pane-a"))
        t += 0.01; rt.pointerMove(to: a, at: t); rt.frame(at: t)
        #expect(rt.state.paneAMoves == 1)

        // Start dragging the inner vertical divider and sweep the pointer across panes A, B, and C.
        let i = try #require(rt.find("inner-split-handle"))
        t += 0.01; rt.pointerDown(at: i, at: t); rt.frame(at: t)
        let before = (rt.state.paneAMoves, rt.state.paneBMoves, rt.state.paneCMoves)

        let b = try #require(rt.find("pane-b"))
        let c = try #require(rt.find("pane-c"))
        t += 0.01; rt.pointerMove(to: a, at: t); rt.frame(at: t)
        #expect(rt.currentCursor() == .resizeNs, "resize cursor holds over sibling pane A")
        t += 0.01; rt.pointerMove(to: b, at: t); rt.frame(at: t)
        t += 0.01; rt.pointerMove(to: c, at: t); rt.frame(at: t)
        #expect(
            (rt.state.paneAMoves, rt.state.paneBMoves, rt.state.paneCMoves) == before,
            "child panes must receive zero pointer moves while any split divider is dragged"
        )

        // Releasing the drag removes the shields so panes receive pointer moves again.
        t += 0.01; rt.pointerUp(at: c, at: t); rt.frame(at: t)
        t += 0.01; rt.pointerMove(to: Vec2(a.x + 5.0, a.y + 5.0), at: t); rt.frame(at: t)
        #expect(rt.state.paneAMoves == before.0 + 1)
    }

    @Test("double press invokes app balance callback independently per handle")
    func doublePressInvokesAppBalanceCallbackIndependentlyPerHandle() throws {
        let rt = mount()
        var t = 0.0

        let o = try #require(rt.find("outer-split-handle"))
        t += 0.02; rt.pointerDown(at: o, at: t); rt.pointerUp(at: o, at: t); rt.frame(at: t)
        t += 0.02; rt.pointerDown(at: o, at: t); rt.pointerUp(at: o, at: t); rt.frame(at: t)
        #expect(rt.state.outerResets == 1)
        #expect(rt.state.innerResets == 0)
        #expect(abs(rt.state.outer - 0.38) < 1e-6, "app callback chose 0.38, not hardcoded 0.5")

        let i = try #require(rt.find("inner-split-handle"))
        t += 0.02; rt.pointerDown(at: i, at: t); rt.pointerUp(at: i, at: t); rt.frame(at: t)
        t += 0.02; rt.pointerDown(at: i, at: t); rt.pointerUp(at: i, at: t); rt.frame(at: t)
        #expect(rt.state.innerResets == 1)
        #expect(abs(rt.state.inner - 0.62) < 1e-6)
    }

    @Test("tab_stop defaults to false and enables fine/coarse arrow steps when opted in")
    func tabStopDefaultsToFalseAndEnablesFineCoarseArrowStepsWhenOptedIn() throws {
        // Default tab_stop is false: Tab does not focus either divider handle.
        let rtDefault = mount()
        var t = 0.0
        pressKey(rtDefault, .tab, clock: &t)
        let focused = rtDefault.elements().first { $0.focused }?.key
        #expect(focused != "outer-split-handle")
        #expect(focused != "inner-split-handle")

        // Opt in to tab_stop(true): Tab focuses handles, arrows step fine/coarse, Home/End clamp,
        // and Enter/Space trigger on_double_press.
        var state = AppState()
        state.tabStop = true
        let rt = mount(state)
        t = 0.0
        t += 0.01
        #expect(rt.accessibilityAction("outer-split-handle", .focus, at: t))
        rt.frame(at: t)
        #expect(try findInfo(rt, "outer-split-handle").focused)

        pressKey(rt, .arrowRight, clock: &t)
        #expect(abs(rt.state.outer - 0.45) < 1e-4)

        pressKey(rt, .arrowRight, shift: true, clock: &t)
        #expect(abs(rt.state.outer - 0.65) < 1e-4)

        pressKey(rt, .end, clock: &t)
        #expect(abs(rt.state.outer - 0.75) < 1e-3)

        pressKey(rt, .home, clock: &t)
        #expect(abs(rt.state.outer - 0.20) < 1e-3)

        pressKey(rt, .enter, clock: &t)
        #expect(rt.state.outerResets == 1)
        #expect(abs(rt.state.outer - 0.38) < 1e-6)

        // Focus inner vertical handle and verify Up/Down fine & coarse steps + Space reset.
        t += 0.01
        #expect(rt.accessibilityAction("inner-split-handle", .focus, at: t))
        rt.frame(at: t)
        #expect(try findInfo(rt, "inner-split-handle").focused)

        pressKey(rt, .arrowDown, clock: &t)
        #expect(abs(rt.state.inner - 0.55) < 1e-4)

        pressKey(rt, .arrowUp, shift: true, clock: &t)
        #expect(abs(rt.state.inner - 0.35) < 1e-4)

        pressKey(rt, .text(" "), clock: &t)
        #expect(rt.state.innerResets == 1)
        #expect(abs(rt.state.inner - 0.62) < 1e-6)
    }

    @Test("accessibility exposes separator role, orientation, label, and range actions")
    func accessibilityExposesSeparatorRoleOrientationLabelAndRangeActions() throws {
        let rt = mount()
        let jsonData = try #require(rt.accessibilityJSON().data(using: .utf8))
        let tree = try #require(try JSONSerialization.jsonObject(with: jsonData) as? [String: Any])

        let outer = try #require(findA11y(tree, key: "outer-split-handle"))
        #expect(outer["role"] as? String == "splitter")
        #expect(outer["name"] as? String == "Resize left and right panes")
        #expect(outer["orientation"] as? String == "vertical")
        let range = try #require(outer["range"] as? [Any])
        let rangeNums = range.compactMap { ($0 as? NSNumber)?.doubleValue }
        #expect(rangeNums.count == 4)
        #expect(abs(rangeNums[0] - 0.4) < 1e-3)
        #expect(abs(rangeNums[1] - 0.2) < 1e-3)
        #expect(abs(rangeNums[2] - 0.75) < 1e-3)
        #expect(abs(rangeNums[3] - 0.05) < 1e-3)
        let actions = try #require(outer["actions"] as? [String])
        #expect(actions.contains("increment"))
        #expect(actions.contains("set-value"))
        #expect(!actions.contains("focus"), "tab_stop defaults to false")

        let inner = try #require(findA11y(tree, key: "inner-split-handle"))
        #expect(inner["role"] as? String == "splitter")
        #expect(inner["name"] as? String == "Resize top and bottom panes")
        #expect(inner["orientation"] as? String == "horizontal")

        // Assistive technology adjusts ratios even when tab_stop is false.
        #expect(rt.accessibilityAction("outer-split-handle", .increment, at: 0.02))
        rt.frame(at: 0.03)
        #expect(abs(rt.state.outer - 0.45) < 1e-4)

        #expect(rt.accessibilityAction("inner-split-handle", .setValue, value: .number(0.95), at: 0.04))
        rt.frame(at: 0.05)
        #expect(abs(rt.state.inner - 0.775) < 1e-3, "SetValue clamps to min_second")
    }

    @Test("lost release on window blur, Escape, and nested unmount recovers cleanly")
    func lostReleaseOnWindowBlurAndEscapeRecoversCleanly() throws {
        let rt = mount()
        var t = 0.0

        // 1. Window loses focus while pointer is held outside the window (lost release).
        let o1 = try #require(rt.find("outer-split-handle"))
        t += 0.01; rt.pointerDown(at: o1, at: t); rt.frame(at: t)
        t += 0.01; rt.pointerMove(to: Vec2(o1.x + 90.0, o1.y), at: t); rt.frame(at: t)
        #expect(abs(rt.state.outer - 0.55) < 1e-3)

        t += 0.01; rt.pointerLeave(at: t)
        t += 0.01; rt.windowFocus(false, at: t); rt.frame(at: t)
        #expect(abs(rt.state.outer - 0.40) < 1e-3, "cancelled drag restores starting ratio")

        // Refocus and verify the drag shield is gone: pane A receives pointer moves again and a fresh drag works.
        t += 0.01; rt.windowFocus(true, at: t)
        let a = try #require(rt.find("pane-a"))
        let beforeA1 = rt.state.paneAMoves
        t += 0.01; rt.pointerMove(to: a, at: t); rt.frame(at: t)
        #expect(rt.state.paneAMoves == beforeA1 + 1, "shield cleared after lost release")

        let o2 = try #require(rt.find("outer-split-handle"))
        t += 0.01; rt.pointerDown(at: o2, at: t); rt.frame(at: t)
        t += 0.01; rt.pointerMove(to: Vec2(o2.x + 60.0, o2.y), at: t); rt.frame(at: t)
        #expect(abs(rt.state.outer - 0.50) < 1e-3)

        // 2. Pressing Escape mid-drag cancels cleanly and removes the shield.
        pressKey(rt, .escape, clock: &t)
        #expect(abs(rt.state.outer - 0.40) < 1e-3)
        let beforeA2 = rt.state.paneAMoves
        t += 0.01; rt.pointerMove(to: Vec2(a.x + 4.0, a.y + 4.0), at: t); rt.frame(at: t)
        #expect(rt.state.paneAMoves == beforeA2 + 1, "shield cleared after Escape cancel")

        // 3. Unmounting a nested split mid-drag recovers cleanly with no stuck shield on remaining panes.
        let i = try #require(rt.find("inner-split-handle"))
        t += 0.01; rt.pointerDown(at: i, at: t); rt.frame(at: t)
        t += 0.01; rt.pointerMove(to: Vec2(i.x, i.y + 40.0), at: t); rt.frame(at: t)
        t += 0.01; rt.update(at: t) { s, _ in s.showInner = false }
        t += 0.01; rt.frame(at: t)
        t += 0.01; rt.frame(at: t)
        let beforeA3 = rt.state.paneAMoves
        t += 0.01; rt.pointerMove(to: Vec2(a.x + 8.0, a.y + 8.0), at: t); rt.frame(at: t)
        #expect(rt.state.paneAMoves == beforeA3 + 1, "shield cleared after unmounting inner split")
    }

    @Test("RTL horizontal drag and arrow keys move in visual direction")
    func rtlHorizontalDragAndArrowKeysMoveInVisualDirection() throws {
        var state = AppState()
        state.rtl = true
        state.tabStop = true
        let rt = mount(state)
        var t = 0.0
        t += 0.01
        #expect(rt.accessibilityAction("outer-split-handle", .focus, at: t))
        rt.frame(at: t)

        // In RTL, first pane sits on the right, so Left widens first pane (+ratio) and Right narrows it (-ratio).
        pressKey(rt, .arrowLeft, clock: &t)
        #expect(abs(rt.state.outer - 0.45) < 1e-4)
        pressKey(rt, .arrowRight, clock: &t)
        #expect(abs(rt.state.outer - 0.40) < 1e-4)

        // In RTL, dragging the divider left widens the first (right-hand) pane.
        let o = try #require(rt.find("outer-split-handle"))
        t += 0.01; rt.pointerDown(at: o, at: t); rt.frame(at: t)
        t += 0.01; rt.pointerMove(to: Vec2(o.x - 60.0, o.y), at: t); rt.frame(at: t)
        t += 0.01; rt.pointerUp(at: Vec2(o.x - 60.0, o.y), at: t); rt.frame(at: t)
        #expect(abs(rt.state.outer - 0.50) < 1e-3)
    }

    @Test("keyless SplitPane measures and clamps via layout callback")
    func keylessSplitPaneMeasuresAndClampsViaLayoutCallback() throws {
        let rt = Runtime<Float>(
            state: 0.5,
            viewport: Vec2(401.0, 200.0),
            pixelScale: 1.0,
            systemDark: true
        ) { ratio, _ in
            let k = Kit.neutral(dark: true)
            return SplitPane<Float>.horizontal(ratio, el().key("left"), el().key("right"))
                .minSizes(100.0, 100.0)
                .onChange { r, next in r = next }
                .build(k)
        }
        rt.frame(at: 0.0)
        let h = try #require(rt.find("split-handle"))
        rt.pointerDown(at: h, at: 0.01); rt.frame(at: 0.01)
        rt.pointerMove(to: Vec2(h.x + 300.0, h.y), at: 0.02); rt.frame(at: 0.02)
        rt.pointerUp(at: Vec2(h.x + 300.0, h.y), at: 0.03); rt.frame(at: 0.03)
        // 401 - 1 = 400 available, min_second = 100 -> max ratio 0.75.
        #expect(abs(rt.state - 0.75) < 1e-3)
    }
}
