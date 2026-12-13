import Testing
import Rune
@testable import RuneKit

/// Upstream e56a8096b `crates/rune-kit/src/shell/tab_strip/group_tests.rs` — TabGroup drag
/// reorder, collapse, tear-out, reattach, hand-off, cancellation and single-tab confinement,
/// driven through a live `Runtime` like the Rust tests.
@Suite("Sync3355 kit: TabGroup drag reorder and tear-out (upstream e56a8096b)")
struct Sync3355KitTabGroupTests {
    struct GroupModel: Sendable {
        var id: String
        var range: Range<Int>
        var collapsed = false
        var color: Color? = nil
        var explicitIds: [String]? = nil
    }

    struct GroupApp {
        var orientation: TabOrientation = .horizontal
        var tabs = ["t0", "t1", "t2", "t3", "t4"]
        var groups: [GroupModel] = [
            GroupModel(id: "alpha", range: 0..<2, color: Color(r: 0.2, g: 0.5, b: 0.9, a: 1)),
            GroupModel(id: "beta", range: 3..<5),
        ]
        var drag = TabDragState()
        var tear: TearOutSpec? = TearOutSpec()
        var layered = false
        var handOffOnTear = false
        var tabReorders: [TabReorder] = []
        var groupPresses: [String] = []
        var groupReorders: [TabGroupReorder] = []
        var groupTearOuts: [TabGroupTearOut] = []
        var groupTearMoves: [TabGroupTearMove] = []
        var applyReorders = true
    }

    static func applyGroupReorder(_ s: inout GroupApp, _ r: TabGroupReorder) {
        let len = r.from.count
        let moved = Array(s.tabs[r.from])
        s.tabs.removeSubrange(r.from)
        s.tabs.insert(contentsOf: moved, at: r.to)
        var movedGroup = s.groups.remove(at: r.fromGroup)
        // Adjust surviving groups' ranges after removing `from` and inserting at `to`.
        for i in s.groups.indices {
            var g = s.groups[i].range
            if g.lowerBound >= r.from.upperBound { g = (g.lowerBound - len)..<(g.upperBound - len) }
            if g.lowerBound >= r.to { g = (g.lowerBound + len)..<(g.upperBound + len) }
            s.groups[i].range = g
        }
        movedGroup.range = r.to..<(r.to + len)
        s.groups.insert(movedGroup, at: r.toGroup)
    }

    static func groupView(_ s: GroupApp) -> El<GroupApp> {
        let k = Kit.neutral(dark: true)
        let vertical = s.orientation == .vertical
        let headerLen: Float = vertical ? 24 : 60
        let groups = s.groups.map { g -> TabGroup<GroupApp> in
            let chip: El<GroupApp> = vertical
                ? el().key("chip-\(g.id)").wFull().h(headerLen)
                : el().key("chip-\(g.id)").size(headerLen, 24)
            var tg = TabGroup<GroupApp>(g.id, range: g.range, header: chip, headerLength: headerLen).collapsed(g.collapsed)
            if let c = g.color { tg = tg.color(c) }
            if let ids = g.explicitIds { tg = tg.tabIds(ids) }
            return tg
        }
        var strip = TabStrip<GroupApp>(key: "strip", orientation: s.orientation)
            .tabs(s.tabs.map { StripTabItem(id: $0, title: "Tab \($0)") })
            .groups(groups)
            .availableWidth(600)
            .dragState(\.drag, current: s.drag)
            .onReorder { s, r, _ in
                let t = s.tabs.remove(at: r.from)
                s.tabs.insert(t, at: r.to)
                s.tabReorders.append(r)
            }
            .onGroupPress { s, id, _ in s.groupPresses.append(id) }
            .onGroupReorder { s, r, _ in
                if s.applyReorders { applyGroupReorder(&s, r) }
                s.groupReorders.append(r)
            }
            .onGroupTearOut { s, t, _ in s.groupTearOuts.append(t) }
            .onGroupTearMove { s, m, _ in
                if m.torn && s.handOffOnTear { s.drag.handOff() }
                s.groupTearMoves.append(m)
            }
        if let tear = s.tear { strip = strip.tearOut(tear) }
        if s.layered {
            var layer: [El<GroupApp>] = []
            let built = strip.buildLayered(s, kit: k, layer: &layer)
            return col().size(600, 400).child(built).children(layer)
        }
        return col().size(600, 400).child(strip.build(s, kit: k))
    }

    /// A runtime with its own clock (`make_rt`: 40 settling frames).
    final class Rig {
        let rt: Runtime<GroupApp>
        var now: Double = 0

        init(_ app: GroupApp) {
            rt = Runtime(state: app, viewport: Vec2(600, 400)) { state, _ in Sync3355KitTabGroupTests.groupView(state) }
            settle()
        }

        var state: GroupApp { rt.state }

        func frame() {
            now += 1.0 / 60.0
            rt.frame(at: now)
        }

        func settle(_ n: Int = 40) {
            for _ in 0..<n { frame() }
        }

        func rect(_ key: String) -> [Float] {
            guard let e = rt.element(byKey: key) else {
                Issue.record("missing element \(key)")
                return [0, 0, 0, 0]
            }
            return e.rect
        }

        func has(_ key: String) -> Bool { rt.elements().contains { $0.key == key } }

        func center(_ key: String) -> Vec2 {
            let r = rect(key)
            return Vec2(r[0] + r[2] / 2, r[1] + r[3] / 2)
        }

        func move(_ p: Vec2) { now += 0.001; rt.pointerMove(to: p, at: now) }
        func down(_ p: Vec2) { now += 0.001; rt.pointerDown(at: p, at: now) }
        func up(_ p: Vec2) { now += 0.001; rt.pointerUp(at: p, at: now) }
        func escape() { now += 0.001; _ = rt.keyDown(KeyEvent(key: .escape, mods: .none), at: now) }
    }

    @Test("Dragging an expanded group reorders past an ungrouped tab and another group without splitting",
          arguments: [TabOrientation.horizontal, .vertical])
    func expandedGroupReorder(_ orientation: TabOrientation) {
        let rig = Rig(GroupApp(orientation: orientation))
        let vertical = orientation == .vertical
        let axis = vertical ? 1 : 0

        // Layout: alpha[t0, t1], ungrouped t2, beta[t3, t4].
        let hAlpha = rig.rect("g-alpha")
        let t0Before = rig.rect("strip-tab-t0")
        let rT2 = rig.rect("strip-tab-t2")
        let rT4 = rig.rect("strip-tab-t4")
        let p = rig.center("g-alpha")

        // 1. Drag alpha past ungrouped tab t2 (but not past beta): lands between t2 and beta.
        let stepPastT2 = (rT2[2 + axis] + 2.0) * 0.75
        rig.move(p)
        rig.down(p)
        let mid = vertical ? Vec2(p.x, p.y + stepPastT2) : Vec2(p.x + stepPastT2, p.y)
        rig.move(mid)
        rig.frame()

        #expect(rig.state.drag.draggingGroup == "alpha")
        guard case .dragging(.reorder(let id, _, let to, _)) = rig.state.drag.groupPhase else {
            Issue.record("\(orientation): expected a group reorder, got \(rig.state.drag.groupPhase)")
            return
        }
        #expect(id == "alpha" && to == 1)
        // Existing single-tab phase stays idle during a group drag (source-compatible).
        #expect(rig.state.drag.phase == .idle)
        #expect(rig.state.drag.draggingIndex == nil)
        // Header and both member tabs glide together by the same delta while t2 steps aside.
        let hNow = rig.rect("g-alpha")
        let t0Now = rig.rect("strip-tab-t0")
        let t1Now = rig.rect("strip-tab-t1")
        let dH = hNow[axis] - hAlpha[axis]
        #expect(dH > 10, "\(orientation): group header moved along the strip (\(dH))")
        #expect(abs((t0Now[axis] - t0Before[axis]) - dH) < 2, "\(orientation): member t0 moves in lockstep with the header")
        #expect(t1Now[axis] > t0Now[axis], "\(orientation): member t1 stays ordered after t0")

        rig.up(mid)
        rig.settle()

        #expect(rig.state.groupReorders == [
            TabGroupReorder(id: "alpha", from: 0..<2, to: 1, fromGroup: 0, toGroup: 0, tabIds: ["t0", "t1"]),
        ])
        #expect(rig.state.tabs == ["t2", "t0", "t1", "t3", "t4"])
        #expect(rig.state.groupPresses.isEmpty, "dragging must not fire onGroupPress")

        // 2. Drag alpha all the way past beta[t3, t4]: beta moves as a whole unit, never split.
        let hAlpha2 = rig.rect("g-alpha")
        let p2 = rig.center("g-alpha")
        let far = (rT4[axis] + rT4[2 + axis] - hAlpha2[axis]) + 100
        rig.move(p2)
        rig.down(p2)
        let end = vertical ? Vec2(p2.x, p2.y + far) : Vec2(p2.x + far, p2.y)
        rig.move(end)
        rig.frame()
        rig.up(end)
        rig.settle()

        #expect(rig.state.groupReorders.count == 2)
        #expect(rig.state.groupReorders.last == TabGroupReorder(id: "alpha", from: 1..<3, to: 3, fromGroup: 0, toGroup: 1, tabIds: ["t0", "t1"]))
        #expect(rig.state.tabs == ["t2", "t3", "t4", "t0", "t1"])
        #expect(rig.state.groups.map(\.id) == ["beta", "alpha"])
        #expect(rig.state.groups.map(\.range) == [1..<3, 3..<5])

        // 3. Drag alpha back to the very start (past beta AND t2).
        let p3 = rig.center("g-alpha")
        rig.move(p3)
        rig.down(p3)
        let back = vertical ? Vec2(p3.x, p3.y - 500) : Vec2(p3.x - 500, p3.y)
        rig.move(back)
        rig.frame()
        rig.up(back)
        rig.settle()

        #expect(rig.state.groupReorders.last == TabGroupReorder(id: "alpha", from: 3..<5, to: 0, fromGroup: 1, toGroup: 0, tabIds: ["t0", "t1"]))
        #expect(rig.state.tabs == ["t0", "t1", "t2", "t3", "t4"])
    }

    @Test("Dragging a collapsed group hides its members and reorders with the full member ids")
    func collapsedGroupReorder() {
        var app = GroupApp()
        app.groups[0].collapsed = true
        let rig = Rig(app)

        #expect(rig.has("g-alpha"), "collapsed header is rendered")
        #expect(!rig.has("strip-tab-t0"), "collapsed member t0 is hidden")
        #expect(!rig.has("strip-tab-t1"), "collapsed member t1 is hidden")
        #expect(rig.has("strip-tab-t2"), "ungrouped t2 is visible")
        #expect(rig.has("strip-tab-t3"), "expanded beta member t3 is visible")

        let p = rig.center("g-alpha")
        rig.move(p)
        rig.down(p)
        rig.move(Vec2(p.x + 500, p.y))
        rig.frame()
        rig.up(Vec2(p.x + 500, p.y))
        rig.settle()

        #expect(rig.state.groupReorders == [
            TabGroupReorder(id: "alpha", from: 0..<2, to: 3, fromGroup: 0, toGroup: 1, tabIds: ["t0", "t1"]),
        ])
        #expect(rig.state.tabs == ["t2", "t3", "t4", "t0", "t1"])
    }

    @Test("Adjacent empty collapsed groups with explicit tab ids swap and tear out")
    func emptyCollapsedGroups() {
        var app = GroupApp()
        app.tabs = ["solo"]
        app.groups = [
            GroupModel(id: "sess-a", range: 0..<0, collapsed: true, explicitIds: ["a1", "a2"]),
            GroupModel(id: "sess-b", range: 0..<0, collapsed: true, explicitIds: ["b1"]),
        ]
        let rig = Rig(app)

        // Drag sess-a right past sess-b (header 60 + gap 2 = 62, half = 31; move 50pt).
        let p = rig.center("g-sess-a")
        rig.move(p)
        rig.down(p)
        rig.move(Vec2(p.x + 50, p.y))
        rig.frame()
        rig.up(Vec2(p.x + 50, p.y))
        rig.settle()

        #expect(rig.state.groupReorders == [
            TabGroupReorder(id: "sess-a", from: 0..<0, to: 0, fromGroup: 0, toGroup: 1, tabIds: ["a1", "a2"]),
        ])
        #expect(rig.state.groups.map(\.id) == ["sess-b", "sess-a"])

        // Tear out sess-b downward: fires TabGroupTearOut with explicit tab ids ["b1"].
        let b = rig.center("g-sess-b")
        rig.move(b)
        rig.down(b)
        rig.move(Vec2(b.x, b.y + 60))
        rig.frame()
        #expect(rig.state.drag.tornOutGroup == "sess-b")
        rig.up(Vec2(b.x, b.y + 60))
        rig.frame()

        #expect(rig.state.groupTearOuts.count == 1)
        #expect(rig.state.groupTearOuts.first?.id == "sess-b")
        #expect(rig.state.groupTearOuts.first?.tabIds == ["b1"])
        #expect(rig.state.groupTearOuts.first?.windowPoint == Vec2(b.x, b.y + 60))
    }

    @Test("Group tear-out threshold, move, reattach and release payload")
    func tearOutReattachRelease() {
        var app = GroupApp()
        app.layered = true
        let rig = Rig(app)
        let p = rig.center("g-alpha")

        rig.move(p)
        rig.down(p)

        // Below detach distance (36pt): not torn out yet.
        rig.move(Vec2(p.x, p.y + 20))
        rig.frame()
        #expect(!rig.state.drag.isTornOut)
        #expect(rig.state.drag.tornOutGroup == nil)
        #expect(rig.state.groupTearMoves.isEmpty)

        // Past detach distance: torn out, layered ghost mounted, tear move reports torn.
        rig.move(Vec2(p.x + 15, p.y + 60))
        rig.frame()
        #expect(rig.state.drag.isTornOut)
        #expect(rig.state.drag.tornOutGroup == "alpha")
        #expect(rig.state.groupTearMoves.count == 1)
        if let mv = rig.state.groupTearMoves.first {
            #expect(mv.id == "alpha")
            #expect(mv.range == 0..<2)
            #expect(mv.tabIds == ["t0", "t1"])
            #expect(mv.torn)
            #expect(mv.windowPoint == Vec2(p.x + 15, p.y + 60))
        }
        #expect(rig.has("strip-list-ghost"), "layered ghost mounted")
        #expect(rig.has("gm-t0") && rig.has("gm-t1"), "the ghost carries the member pills")

        // Drag back within reattach distance (24pt): docks cleanly and emits torn == false.
        rig.move(Vec2(p.x + 10, p.y + 10))
        rig.frame()
        #expect(!rig.state.drag.isTornOut)
        #expect(rig.state.drag.tornOutGroup == nil)
        #expect(rig.state.groupTearMoves.count == 2)
        #expect(rig.state.groupTearMoves.last?.torn == false)

        // Out again past 36pt and release: fires onGroupTearOut with the full payload.
        rig.move(Vec2(p.x + 25, p.y + 70))
        rig.frame()
        #expect(rig.state.drag.isTornOut)
        rig.up(Vec2(p.x + 25, p.y + 70))
        rig.frame()

        #expect(rig.state.drag.groupPhase == .idle)
        #expect(rig.state.groupTearOuts == [
            TabGroupTearOut(id: "alpha", range: 0..<2, tabIds: ["t0", "t1"], offset: Vec2(25, 70), windowPoint: Vec2(p.x + 25, p.y + 70)),
        ])
        #expect(rig.state.groupReorders.isEmpty)
    }

    @Test("A lone group respects TearOutSpec.lone and hand-off hides the ghost")
    func loneGroupAndHandOff() {
        func loneApp(_ lone: Bool) -> GroupApp {
            var app = GroupApp()
            app.tabs = ["t0", "t1"]
            app.groups = [GroupModel(id: "only", range: 0..<2)]
            app.tear = TearOutSpec(lone: lone)
            app.layered = true
            app.handOffOnTear = true
            return app
        }

        let no = Rig(loneApp(false))
        let p = no.center("g-only")
        no.move(p)
        no.down(p)
        no.move(Vec2(p.x, p.y + 80))
        no.frame()
        #expect(!no.state.drag.isTornOut, "a lone group stays by default")
        #expect(no.state.groupTearMoves.isEmpty)

        let yes = Rig(loneApp(true))
        let q = yes.center("g-only")
        yes.move(q)
        yes.down(q)
        yes.move(Vec2(q.x, q.y + 80))
        yes.frame()
        #expect(yes.state.drag.isTornOut, "TearOutSpec.lone lets the only group tear out")
        #expect(yes.state.drag.handedOff, "handOff works for torn-out groups")
        #expect(!yes.has("strip-list-ghost"), "handOff suppresses the strip's layered ghost")
    }

    @Test("Cancelling a group drag via Escape, drag-back or cancel() fires nothing")
    func cancellation() {
        let rig = Rig(GroupApp())
        let p = rig.center("g-alpha")

        // 1. Escape during a group reorder cancels cleanly.
        rig.move(p)
        rig.down(p)
        rig.move(Vec2(p.x + 200, p.y))
        rig.frame()
        #expect(rig.state.drag.draggingGroup == "alpha")
        rig.escape()
        rig.frame()
        #expect(rig.state.drag.groupPhase == .idle)
        #expect(rig.state.groupReorders.isEmpty)
        #expect(rig.state.groupTearOuts.isEmpty)
        #expect(rig.state.groupPresses.isEmpty)
        rig.up(Vec2(p.x + 200, p.y))
        rig.settle()

        // 2. Escape during a group tear-out cancels cleanly.
        rig.move(p)
        rig.down(p)
        rig.move(Vec2(p.x, p.y + 80))
        rig.frame()
        #expect(rig.state.drag.tornOutGroup == "alpha")
        rig.escape()
        rig.frame()
        #expect(rig.state.drag.groupPhase == .idle)
        #expect(!rig.state.drag.isTornOut)
        #expect(rig.state.groupTearOuts.isEmpty)
        rig.up(Vec2(p.x, p.y + 80))
        rig.settle()

        // 3. Past a neighbour and back to the origin: no reorder, no press.
        rig.move(p)
        rig.down(p)
        rig.move(Vec2(p.x + 200, p.y))
        rig.frame()
        rig.move(Vec2(p.x + 2, p.y))
        rig.frame()
        rig.up(Vec2(p.x + 2, p.y))
        rig.settle()
        #expect(rig.state.drag.groupPhase == .idle)
        #expect(rig.state.groupReorders.isEmpty)
        #expect(rig.state.groupPresses.isEmpty)

        // 4. A programmatic `TabDragState.cancel()` drops a group drag in flight.
        rig.move(p)
        rig.down(p)
        rig.move(Vec2(p.x + 120, p.y))
        rig.frame()
        #expect(rig.state.drag.draggingGroup == "alpha")
        rig.now += 0.001
        rig.rt.update(at: rig.now) { s, _ in s.drag.cancel() }
        rig.frame()
        #expect(rig.state.drag.groupPhase == .idle)
        rig.up(Vec2(p.x + 120, p.y))
        rig.frame()
        #expect(rig.state.groupReorders.isEmpty)
    }

    @Test("Header click, single-tab confinement and the group accent")
    func headerClickConfinementAccent() {
        let rig = Rig(GroupApp())

        // 1. Accent bars on alpha's two expanded members, none on ungrouped or uncoloured tabs.
        #expect(rig.rt.elements().filter { $0.key == "group-accent" }.count == 2)

        // 2. A plain click on the header fires onGroupPress without starting a drag.
        let g = rig.center("g-alpha")
        rig.move(g)
        rig.down(g)
        rig.up(g)
        rig.frame()
        #expect(rig.state.groupPresses == ["alpha"])
        #expect(rig.state.groupReorders.isEmpty)

        // 3. A single-tab reorder inside alpha stays confined to alpha (0..<2).
        let t = rig.center("strip-tab-t0")
        rig.move(t)
        rig.down(t)
        rig.move(Vec2(t.x + 400, t.y))
        rig.frame()
        rig.up(Vec2(t.x + 400, t.y))
        rig.settle()
        #expect(rig.state.tabReorders == [TabReorder(id: "t0", from: 0, to: 1)])
        #expect(rig.state.tabs == ["t1", "t0", "t2", "t3", "t4"])

        // 4. Ungrouped t2 cannot drag into alpha or beta.
        let u = rig.center("strip-tab-t2")
        rig.move(u)
        rig.down(u)
        rig.move(Vec2(u.x + 200, u.y))
        rig.frame()
        rig.up(Vec2(u.x + 200, u.y))
        rig.settle()
        #expect(rig.state.tabReorders.count == 1, "ungrouped t2 stayed between alpha and beta")
    }

    // MARK: Pure lane / partition math (`group.rs`)

    @Test("Group lanes resolve monotonically across mixed-width units and map destinations")
    func laneResolve() {
        let units = [
            TabStripUnit(tabRange: 0..<2, groupIndex: 0, span: 100),
            TabStripUnit(tabRange: 2..<3, groupIndex: nil, span: 40),
            TabStripUnit(tabRange: 3..<5, groupIndex: 1, span: 120),
        ]
        let lane = TabGroupLane(
            id: "alpha", groupIndex: 0, unitIndex: 0, loUnit: 0, hiUnit: 3, range: 0..<2,
            tabIds: ["t0", "t1"], headerPitch: 62, dragSpan: 100, units: units, tear: nil
        )
        #expect(lane.minDelta() == 0)
        #expect(lane.maxDelta() == 160)
        #expect(lane.resolve(19).0 == 0)
        #expect(lane.resolve(20).0 == 1)
        let past = lane.resolve(100)
        #expect(past.0 == 2 && past.1 == 100 && past.2 == 3 && past.3 == 1)
        #expect(lane.resolve(1000).1 == 160)
        #expect(lane.over(-62) && !lane.over(-63) && lane.over(222) && !lane.over(223))
        #expect(lane.destination(1) == (1, 0))
    }

    @Test("Prepared groups clamp to the unpinned partition, never overlap, and collapse members")
    func prepareGroups() {
        let slots = ["p", "a", "b", "c", "d"].enumerated().map { TabSlot(id: $1, pinned: $0 == 0) }
        let header: El<Int> = el()
        let prepared = PreparedTabGroups<Int>.prepare(
            [
                TabGroup<Int>("late", range: 2..<9, header: header, headerLength: 30),
                TabGroup<Int>("early", range: 0..<3, header: header, headerLength: -5).collapsed(true),
            ],
            slots: slots, pinned: 1, gap: 2
        )
        #expect(prepared.groups.map(\.id) == ["early", "late"])
        #expect(prepared.groups.map(\.range) == [1..<3, 3..<5])
        #expect(prepared.hidden == [false, true, true, false, false])
        #expect(prepared.tabGroup == [nil, 0, 0, 1, 1])
        #expect(prepared.tabIds == [["a", "b"], ["c", "d"]])
        #expect(prepared.headerRoom == [0, 2, 0, 32, 0, 0])
        #expect(prepared.boundaries == [false, true, false, true, false, true])

        let layout = prepared.layout(pitches: [40, 0, 0, 50, 50], pinned: 1, broken: Array(repeating: false, count: 6), gap: 2, tear: TearOutSpec())
        #expect(layout.tabUnit == [nil, 0, 0, 1, 1])
        #expect(layout.lanes.map(\.dragSpan) == [2, 132])
        #expect(layout.lanes.allSatisfy { $0.tear != nil })
    }
}
