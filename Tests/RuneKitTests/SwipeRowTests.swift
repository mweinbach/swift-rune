#if !RuneKitCoreOnly || RuneKitSwipeRow
import Rune
import RuneKit
import Testing

@Suite("Swipe trays, row activation and companion context menus")
struct SwipeRowTests {
    private final class Counter {
        var builds = 0
    }

    private struct App {
        var swipe = SwipeState<Int>()
        var direction: Direction = .ltr
        var reduced = false
        var log: [String] = []
        var taps: [Int] = []
        let counter = Counter()
    }

    private static func actions(_ i: Int) -> SwipeActions {
        SwipeActions()
            .leading(SwipeAction("pin", "Pin").tone(.accent)
                .onTrigger { (s: inout App) in s.log.append("\(i):pin") })
            .trailing(SwipeAction("archive", "Archive").tone(.info)
                .onTrigger { (s: inout App) in s.log.append("\(i):archive") })
            .trailing(SwipeAction("delete", "Delete").danger()
                .onTriggerTx { (s: inout App, _: inout Tx) in s.log.append("\(i):delete") })
            .trailing(SwipeAction("locked", "Locked").disabled()
                .onTrigger { (s: inout App) in s.log.append("\(i):locked") })
    }

    private static func view(_ s: App, _ cx: Cx<App>) -> El<App> {
        s.counter.builds += 1
        let kit = Kit.neutral(dark: true)
        let reduced = s.reduced || cx.isReducedMotion()
        var layer: [El<App>] = []
        let rows: El<App> = col().key("inbox-list").wFull().growth()
            .virtualRows(20, 48, key: { _, i in "row-\(i)" }) { state, i in
                let inner = ListRow<App>("Message \(i)").description("Swipe left or right")
                    .onPress { $0.taps.append(i) }.build(kit).h(48)
                return SwipeRow("row-\(i)", id: i, state: state.swipe, child: inner)
                    .role("listitem").label("Message \(i)").direction(state.direction)
                    .reducedMotion(reduced).actions(actions(i)).bind(\App.swipe).build(kit: kit)
            }
        let list: El<App> = col().key("inbox-scroll").sizeFull().scrollY().child(rows)
        swipeContextMenu("inbox", state: s.swipe, lens: \App.swipe, actionsFor: actions, kit: kit, layer: &layer)
        return root(col().sizeFull().child(list), layer)
    }

    private final class Driver {
        let rt: Runtime<App>
        var time: Double = 0

        init(height: Float = 320, rtl: Bool = false, reduced: Bool = false) {
            rt = Runtime(state: App(direction: rtl ? .rtl : .ltr, reduced: reduced),
                         viewport: Vec2(360, height)) { state, cx in SwipeRowTests.view(state, cx) }
            settle()
        }

        func frame() {
            time += 1 / 60
            _ = rt.frame(at: time)
        }

        func settle() {
            frame()
            rt.settleAll()
            frame()
        }

        func node(_ key: String) -> AccessibilityNode? {
            func find(_ node: AccessibilityNode) -> AccessibilityNode? {
                if node.id == key { return node }
                for child in node.children {
                    if let hit = find(child) { return hit }
                }
                return nil
            }
            return find(rt.accessibilitySnapshot())
        }

        func touch(_ phase: TouchPhase, _ x: Float, _ y: Float, _ dt: Double = 0, id: UInt64 = 1) {
            time += dt
            rt.touch(id: id, phase: phase, at: Vec2(x, y), time: time)
        }

        func tap(_ point: Vec2) {
            rt.pointerDown(at: point, at: time)
            time += 0.01
            rt.pointerUp(at: point, at: time)
            frame()
        }
    }

    @Test("Horizontal touch supersedes ListRow, the revealed action closes, and rows share a tray")
    func partial() throws {
        let d = Driver()
        let rt = d.rt
        let builds = rt.state.counter.builds
        d.touch(.started, 100, 24)
        d.touch(.moved, 160, 24, 0.20)
        #expect(rt.state.counter.builds == builds)
        d.touch(.ended, 160, 24, 0.30)
        d.settle()
        #expect(rt.state.swipe.openRow?.id == 0)
        #expect(rt.state.swipe.openRow?.side == .leading)
        #expect(rt.state.taps.isEmpty)
        try rt.tryClick(swipeActionKey("row-0", "pin"))
        d.settle()
        #expect(rt.state.log == ["0:pin"])
        #expect(rt.state.swipe.openRow == nil)

        d.touch(.started, 300, 24, id: 2)
        d.touch(.moved, 140, 24, 0.30, id: 2)
        d.touch(.ended, 140, 24, 0.30, id: 2)
        d.settle()
        #expect(rt.state.swipe.openRow?.id == 0 && rt.state.swipe.openRow?.side == .trailing)
        d.touch(.started, 60, 72, id: 3)
        d.touch(.moved, 125, 72, 0.30, id: 3)
        d.touch(.ended, 125, 72, 0.30, id: 3)
        d.settle()
        #expect(rt.state.swipe.openRow?.id == 1 && rt.state.swipe.openRow?.side == .leading)
        #expect(!rt.state.swipe.isOpen(0))
    }

    @Test("A full swipe gives one impact without rebuilding and commits the first action")
    func full() {
        let d = Driver()
        let rt = d.rt
        _ = rt.takeHaptics()
        d.touch(.started, 20, 24)
        d.touch(.moved, 180, 24, 0.05)
        d.frame()
        #expect(rt.takeHaptics().isEmpty)
        let builds = rt.state.counter.builds
        d.touch(.moved, 265, 24, 0.05)
        d.frame()
        #expect(rt.takeHaptics() == [.impact(.medium)])
        d.touch(.moved, 310, 24, 0.07)
        d.frame()
        #expect(rt.takeHaptics().isEmpty)
        #expect(rt.state.counter.builds == builds)
        d.touch(.ended, 310, 24, 0.05)
        d.settle()
        #expect(rt.state.log == ["0:pin"])
        #expect(rt.state.swipe.openRow == nil)
        d.touch(.started, 340, 72, id: 2)
        d.touch(.moved, 60, 72, 0.1, id: 2)
        d.frame()
        #expect(rt.takeHaptics() == [.impact(.medium)])
        d.touch(.ended, 60, 72, 0.05, id: 2)
        d.settle()
        #expect(rt.state.log == ["0:pin", "1:archive"])
    }

    @Test("Cancelled touch restores the row and a vertical pan scrolls the list")
    func cancel() {
        let d = Driver(height: 200)
        d.touch(.started, 20, 24)
        d.touch(.moved, 280, 24, 0.1)
        d.touch(.cancelled, 280, 24, 0.05)
        d.settle()
        #expect(d.rt.state.log.isEmpty)
        #expect(d.rt.state.swipe.phase == .closed)
        d.touch(.started, 180, 160, id: 2)
        for i in 1...5 { d.touch(.moved, 180, 160 - Float(i) * 20, 0.02, id: 2) }
        d.touch(.ended, 180, 60, 0.02, id: 2)
        d.frame()
        #expect(d.rt.scrollOffset64(forKey: "inbox-scroll").y > 0)
        #expect(d.rt.state.swipe.phase == .closed)
        #expect(d.rt.state.taps.isEmpty)
    }

    @Test("Mouse drag leaves the press to ListRow")
    func mouse() {
        let d = Driver(height: 240)
        d.rt.pointerDown(at: Vec2(40, 24), at: d.time)
        d.rt.pointerMove(to: Vec2(220, 24), at: d.time + 0.01)
        d.rt.pointerUp(at: Vec2(220, 24), at: d.time + 0.02)
        d.time += 0.03
        d.settle()
        #expect(d.rt.state.swipe.phase == .closed)
        #expect(d.rt.state.log.isEmpty)
        #expect(d.rt.state.taps == [0])
        d.tap(Vec2(120, 72))
        #expect(d.rt.state.taps == [0, 1])
    }

    @Test("Secondary press, Shift+F10 and ContextMenu target the active row")
    func context() throws {
        let d = Driver()
        let rt = d.rt
        rt.secondaryDown(at: Vec2(120, 24), at: d.time)
        rt.secondaryUp(at: Vec2(120, 24), at: d.time + 0.01)
        d.settle()
        #expect(rt.state.swipe.contextMenuFor(0) == Vec2(120, 24))
        #expect(d.node("pin") != nil)
        #expect(d.node("delete") != nil)
        try rt.tryClick("delete")
        d.settle()
        #expect(rt.state.log == ["0:delete"])
        #expect(rt.state.swipe.contextMenu == nil)

        d.tap(Vec2(120, 72))
        _ = rt.keyDown(KeyEvent(key: .f(10), mods: Mods(shift: true)), at: d.time)
        d.settle()
        #expect(rt.state.swipe.contextMenuFor(1) != nil)
        _ = rt.keyDown(KeyEvent(key: .escape), at: d.time)
        d.settle()
        #expect(rt.state.swipe.contextMenu == nil)
        d.tap(Vec2(120, 120))
        _ = rt.keyDown(KeyEvent(key: .contextMenu), at: d.time)
        d.settle()
        #expect(rt.state.swipe.contextMenuFor(2) != nil)
    }

    @Test("Only enabled actions are dispatched through the row's accessibility node")
    func accessibility() throws {
        let d = Driver(height: 240)
        let row = try #require(d.node("row-0"))
        #expect(row.customActions.map(\.description) == ["Pin", "Archive", "Delete"])
        let archive = try #require(row.customActions.first { $0.description == "Archive" })
        #expect(d.rt.accessibilityCustomAction("row-0", actionID: archive.id, at: d.time))
        d.frame()
        #expect(d.rt.state.log == ["0:archive"])
        #expect(!d.rt.accessibilityCustomAction("row-0", name: "locked", at: d.time))
    }

    @Test("RTL reverses the physical offset and reduced motion still settles")
    func rtl() {
        let d = Driver(height: 200, rtl: true, reduced: true)
        d.touch(.started, 260, 24)
        d.touch(.moved, 200, 24, 0.2)
        d.touch(.ended, 200, 24, 0.3)
        d.settle()
        #expect(d.rt.state.swipe.openRow?.id == 0)
        #expect(d.rt.state.swipe.openRow?.side == .leading)
        #expect(d.rt.state.swipe.physicalOffsetFor(0, rtl: true) == -76)
    }

    @Test("A plain custom child also supports commit")
    func custom() {
        let rt = Runtime(state: App(), viewport: Vec2(320, 80)) { app, cx in
            SwipeRow("custom", 1, app.swipe, text("Custom plain row").h(44))
                .leading(SwipeAction("ok", "Done").onTrigger { (s: inout App) in s.log.append("done") })
                .bind(\App.swipe).withCx(cx).build(kit: .neutral(dark: true))
        }
        _ = rt.frame(at: 0)
        rt.touch(id: 1, phase: .started, at: Vec2(20, 22), time: 0)
        rt.touch(id: 1, phase: .moved, at: Vec2(260, 22), time: 0.1)
        rt.touch(id: 1, phase: .ended, at: Vec2(260, 22), time: 0.15)
        _ = rt.frame(at: 0.16)
        #expect(rt.state.log == ["done"])
    }
}
#endif

#if !RuneKitCoreOnly || (RuneKitSwipeRow && RuneKitSortable)
extension SwipeRowTests {
    private struct Board {
        var rows = ["a", "b", "c"]
        var swipe = SwipeState<String>()
        var sortable = SortableState()
    }

    @Test func verticalDragsHandOffToTheListButHorizontalSwipesStayWithTheRow() throws {
        let rt = Runtime(state: Board(), viewport: Vec2(240, 200)) { state, _ in
            let kit = Kit.neutral(dark: true)
            let items: [SortableItem<Board>] = state.rows.map { id in
                let row = SwipeRow("swipe-\(id)", id: id, state: state.swipe, child: text(id).h(40))
                    .reducedMotion(true)
                    .leading(SwipeAction("pin", "Pin").onTrigger { (_: inout Board) in })
                    .bind(\Board.swipe).build(kit: kit)
                return SortableItem(id, id, row)
            }
            let list = SortableList<Board>("sboard").gap(4).items(items).state(state.sortable, \.sortable)
                .onMoveTx { state, move, tx in
                    let item = state.rows.remove(at: move.fromIndex)
                    state.rows.insert(item, at: move.toIndex)
                    tx.instant()
                }
                .build(kit)
            return col().sizeFull().child(list)
        }
        func tick() { _ = rt.frame(at: rt.currentTime + 1.0 / 60) }
        func start(_ point: Vec2) {
            rt.pointerMove(to: point, at: rt.currentTime)
            rt.pointerDown(at: point, at: rt.currentTime)
        }
        _ = rt.frame(at: 0)
        tick()
        let a = try #require(rt.element(byKey: "swipe-a")?.rect), c = try #require(rt.element(byKey: "swipe-c")?.rect)
        let x = a[0] + 40, y = a[1] + a[3] * 0.5, drop = Vec2(x, c[1] + c[3] * 0.8)
        start(Vec2(x, y))
        rt.pointerMove(to: Vec2(x, y + 10), at: rt.currentTime)
        tick()
        #expect(rt.state.sortable.draggingId == "a")
        rt.pointerMove(to: drop, at: rt.currentTime)
        tick()
        rt.pointerUp(at: drop, at: rt.currentTime)
        tick()
        #expect(rt.state.rows == ["b", "c", "a"])
        #expect(rt.state.sortable.draggingId == nil)

        let b = try #require(rt.element(byKey: "swipe-b")?.rect)
        let bx = b[0] + 30, by = b[1] + b[3] * 0.5
        start(Vec2(bx, by))
        rt.pointerMove(to: Vec2(bx + 30, by), at: rt.currentTime)
        rt.pointerMove(to: Vec2(bx + 30, by + 90), at: rt.currentTime)
        tick()
        #expect(rt.state.sortable.draggingId == nil)
        rt.pointerUp(at: Vec2(bx + 30, by + 90), at: rt.currentTime)
        tick()
        #expect(rt.state.rows == ["b", "c", "a"])
        #expect(rt.state.swipe.openRow == nil)

        let b2 = try #require(rt.element(byKey: "swipe-b")?.rect)
        let y2 = b2[1] + b2[3] * 0.5
        start(Vec2(bx, y2))
        rt.pointerMove(to: Vec2(bx, y2 + 24), at: rt.currentTime)
        tick()
        #expect(rt.state.sortable.draggingId == "b")
        _ = rt.keyDown(KeyEvent(key: .escape), at: rt.currentTime)
        rt.pointerUp(at: Vec2(bx, y2 + 24), at: rt.currentTime)
        tick()
        #expect(rt.state.sortable.draggingId == nil)
        #expect(rt.state.rows == ["b", "c", "a"])

        let b3 = try #require(rt.element(byKey: "swipe-b")?.rect)
        let ty = b3[1] + b3[3] * 0.5
        let now = rt.currentTime
        rt.touch(id: 1, phase: .started, at: Vec2(20, ty), time: now)
        rt.touch(id: 1, phase: .moved, at: Vec2(80, ty), time: now + 0.1)
        rt.touch(id: 1, phase: .ended, at: Vec2(80, ty), time: now + 0.2)
        tick()
        #expect(rt.state.sortable.draggingId == nil)
        #expect(rt.state.swipe.openRow?.id == "b")
        #expect(rt.state.swipe.openRow?.side == .leading)
    }
}
#endif
