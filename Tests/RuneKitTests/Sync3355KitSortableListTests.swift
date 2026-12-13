#if !RuneKitCoreOnly || RuneKitSortable
import Testing
import Rune
import RuneKit

// Port of upstream `crates/rune-kit/src/sortable/list_tests.rs` (4f64f825d).

@Suite("SortableList runtime (upstream 4f64f825d list_tests.rs)")
struct Sync3355KitSortableListTests {
    struct Card: Equatable {
        var id: String
        var label: String
        var height: Float
    }

    struct GroupModel {
        var id: String
        var label: String
        var collapsed: Bool
        var items: [Card]
    }

    struct GroupedApp {
        var groups: [GroupModel]
        var sortable: SortableState
        var moves: [SortableMove] = []
        var keyboardMode: SortableKeyboardMode
        var scrollable: Bool

        mutating func applyMove(_ mv: SortableMove) {
            moves.append(mv)
            guard let fromG = groups.firstIndex(where: { $0.id == mv.fromGroup }) else {
                Issue.record("source group exists")
                return
            }
            let item = groups[fromG].items.remove(at: mv.fromIndex)
            guard let toG = groups.firstIndex(where: { $0.id == mv.toGroup }) else {
                Issue.record("destination group exists")
                return
            }
            groups[toG].items.insert(item, at: mv.toIndex)
        }

        func ids(_ groupId: String) -> [String] {
            groups.first { $0.id == groupId }?.items.map(\.id) ?? []
        }
    }

    /// Drives a `Runtime` with upstream's `frame(dt)` stepping on top of Swift's absolute clock.
    final class Driver<S> {
        let rt: Runtime<S>
        var clock: Double = 0

        init(_ rt: Runtime<S>) {
            self.rt = rt
            rt.frame(at: 0)
        }

        func frame(_ dt: Double = 1.0 / 60.0) {
            clock += dt
            rt.frame(at: clock)
        }

        func pointerMove(_ x: Float, _ y: Float) { rt.pointerMove(to: Vec2(x, y), at: clock) }
        func pointerDown(_ x: Float, _ y: Float) { rt.pointerDown(at: Vec2(x, y), at: clock) }
        func pointerUp(_ x: Float, _ y: Float) { rt.pointerUp(at: Vec2(x, y), at: clock) }
        func key(_ ev: KeyEvent) { _ = rt.keyDown(ev, at: clock) }

        func rect(_ key: String) -> [Float] {
            guard let info = rt.element(byKey: key) else {
                Issue.record("element \(key) should exist")
                return [0, 0, 0, 0]
            }
            return info.rect
        }

        var lastAnnouncement: String? { rt.lastAnnouncement?.text }
    }

    static func groupedView(_ s: GroupedApp) -> El<GroupedApp> {
        let k = Kit.neutral(dark: true)
        let groups = s.groups.map { g in
            SortableGroup<GroupedApp>(g.id, g.label)
                .collapsed(g.collapsed)
                .items(g.items.map { c in
                    SortableItem<GroupedApp>(c.id, c.label, el().wFull().h(c.height).child(text(c.label)))
                })
        }
        let list = SortableList<GroupedApp>("board")
            .label("Task board")
            .groups(groups)
            .gap(4.0)
            .groupGap(12.0)
            .scrollable(s.scrollable)
            .keyboardMode(s.keyboardMode)
            .state(s.sortable, \.sortable)
            .onMoveTx { s, mv, tx in
                s.applyMove(mv)
                tx.instant()
            }
            .build(k)
        return col().wFull().hFull().child(list)
    }

    static func groupedRuntime(_ app: GroupedApp, _ viewport: Vec2) -> Driver<GroupedApp> {
        let rt = Runtime(state: app, viewport: viewport, systemDark: true) { s, _ in groupedView(s) }
        let d = Driver(rt)
        d.frame()
        return d
    }

    @Test("Runtime mixed-height pointer reorder uses measured midpoints")
    func runtimeMixedHeightPointerReorderUsesMeasuredMidpoints() {
        struct FlatApp {
            var items: [Card]
            var sortable: SortableState
        }
        let app = FlatApp(
            items: [
                Card(id: "s", label: "Short", height: 24.0),
                Card(id: "t", label: "Tall", height: 100.0),
                Card(id: "m", label: "Medium", height: 40.0),
            ],
            sortable: SortableState()
        )
        let rt = Runtime(state: app, viewport: Vec2(240, 300), systemDark: true) { s, _ in
            let k = Kit.neutral(dark: true)
            let list = SortableList<FlatApp>("mixed")
                .items(s.items.map { c in
                    SortableItem<FlatApp>(c.id, c.label, el().wFull().h(c.height).child(text(c.label)))
                })
                .gap(4.0)
                .state(s.sortable, \.sortable)
                .onMove { s, mv in
                    let item = s.items.remove(at: mv.fromIndex)
                    s.items.insert(item, at: mv.toIndex)
                }
                .build(k)
            return col().size(240.0, 300.0).child(list)
        }
        let d = Driver(rt)
        d.frame()

        let rShort = d.rect(itemKey("mixed", "s"))
        let rTall = d.rect(itemKey("mixed", "t"))
        let tallMid = rTall[1] + rTall[3] * 0.5

        // Drag short card down, but stop BEFORE tall card's midpoint -> no reorder.
        let sx = rShort[0] + 20.0
        let sy = rShort[1] + rShort[3] * 0.5
        d.pointerMove(sx, sy)
        d.pointerDown(sx, sy)
        d.pointerMove(sx, tallMid - 10.0)
        d.frame()
        d.pointerUp(sx, tallMid - 10.0)
        d.frame()
        #expect(rt.state.items.map(\.id) == ["s", "t", "m"], "stopping above tall card's midpoint keeps original order")

        // Drag short card PAST tall card's midpoint -> lands at index 1.
        d.pointerMove(sx, sy)
        d.pointerDown(sx, sy)
        d.pointerMove(sx, tallMid + 10.0)
        d.frame()
        d.pointerUp(sx, tallMid + 10.0)
        d.frame()
        #expect(rt.state.items.map(\.id) == ["t", "s", "m"], "crossing tall card's midpoint drops short card after it")
    }

    @Test("Runtime scrolled two groups edge auto-scroll and cross-group drop")
    func runtimeScrolledTwoGroupsEdgeAutoScrollAndCrossGroupDrop() {
        let app = GroupedApp(
            groups: [
                GroupModel(
                    id: "g1",
                    label: "Backlog",
                    collapsed: false,
                    items: (0..<6).map { Card(id: "a\($0)", label: "Alpha \($0)", height: 36.0) }
                ),
                GroupModel(
                    id: "g2",
                    label: "Archive",
                    collapsed: false,
                    items: [
                        Card(id: "b0", label: "Beta 0", height: 48.0),
                        Card(id: "b1", label: "Beta 1", height: 48.0),
                    ]
                ),
            ],
            sortable: SortableState().autoScroll(AutoScrollConfig().edgeZone(40.0).maxSpeed(600.0).minSpeed(120.0)),
            keyboardMode: .standard,
            scrollable: true
        )

        // Short viewport (160pt tall) so Group 2 ("Archive") starts completely below the fold.
        let d = Self.groupedRuntime(app, Vec2(240, 160))

        let rA0 = d.rect(itemKey("board", "a0"))
        let rB0Before = d.rect(itemKey("board", "b0"))
        #expect(rB0Before[1] > 160.0, "Group 2 starts below the 160pt viewport: y=\(rB0Before[1])")

        // Grab a0 and drag past the bottom edge of the 160pt viewport (y = 158).
        let sx = rA0[0] + 20.0
        let sy = rA0[1] + rA0[3] * 0.5
        d.pointerMove(sx, sy)
        d.pointerDown(sx, sy)
        d.pointerMove(sx, 158.0)
        // Advance frames while pointer stays held at the bottom edge so dragRepeatAfter scrolls down.
        for _ in 0..<45 {
            d.frame()
        }

        let rB0After = d.rect(itemKey("board", "b0"))
        #expect(
            rB0After[1] < rB0Before[1] - 100.0,
            "edge auto-scroll should have scrolled Group 2 into view: before=\(rB0Before[1]), after=\(rB0After[1])"
        )

        // Move pointer over b1's lower half and release to drop a0 into Group 2!
        let rB1 = d.rect(itemKey("board", "b1"))
        let dropY = min(rB1[1] + rB1[3] * 0.75, 155.0)
        d.pointerMove(sx, dropY)
        d.frame()
        d.pointerUp(sx, dropY)
        d.frame()

        #expect(d.rt.state.moves.count == 1)
        #expect(d.rt.state.moves.first?.fromGroup == "g1")
        #expect(d.rt.state.moves.first?.toGroup == "g2")
        #expect(d.rt.state.ids("g2").contains("a0"))
        #expect(!d.rt.state.ids("g1").contains("a0"))

        // Verify auto-scroll stopped cleanly after drop (no further scroll drift across 15 frames).
        let yAfterDrop = d.rect(itemKey("board", "b0"))[1]
        for _ in 0..<15 {
            d.frame()
        }
        let yLater = d.rect(itemKey("board", "b0"))[1]
        #expect(abs(yLater - yAfterDrop) < 0.5, "auto-scroll must stop cleanly after release: before=\(yAfterDrop), after=\(yLater)")
    }

    @Test("Runtime pointer drop into an empty group and onto a header")
    func runtimePointerDropIntoEmptyGroupAndOntoHeader() {
        let app = GroupedApp(
            groups: [
                GroupModel(
                    id: "g1",
                    label: "Inbox",
                    collapsed: false,
                    items: [
                        Card(id: "x1", label: "Item 1", height: 32.0),
                        Card(id: "x2", label: "Item 2", height: 32.0),
                    ]
                ),
                GroupModel(id: "g2", label: "Empty", collapsed: false, items: []),
            ],
            sortable: SortableState(),
            keyboardMode: .standard,
            scrollable: false
        )

        let d = Self.groupedRuntime(app, Vec2(240, 300))

        // 1. Drag x1 into empty group g2's empty drop zone.
        let rX1 = d.rect(itemKey("board", "x1"))
        let rEmpty = d.rect("board-empty-g2")
        d.pointerMove(rX1[0] + 20.0, rX1[1] + 16.0)
        d.pointerDown(rX1[0] + 20.0, rX1[1] + 16.0)
        d.pointerMove(rEmpty[0] + 20.0, rEmpty[1] + rEmpty[3] * 0.5)
        d.frame()
        d.pointerUp(rEmpty[0] + 20.0, rEmpty[1] + rEmpty[3] * 0.5)
        d.frame()
        #expect(d.rt.state.ids("g1") == ["x2"])
        #expect(d.rt.state.ids("g2") == ["x1"])

        // 2. Drag x2 onto g2's header -> appends after x1!
        let rX2 = d.rect(itemKey("board", "x2"))
        let rHdr = d.rect(groupHeaderKey("board", "g2"))
        d.pointerMove(rX2[0] + 20.0, rX2[1] + 16.0)
        d.pointerDown(rX2[0] + 20.0, rX2[1] + 16.0)
        d.pointerMove(rHdr[0] + 20.0, rHdr[1] + rHdr[3] * 0.5)
        d.frame()
        d.pointerUp(rHdr[0] + 20.0, rHdr[1] + rHdr[3] * 0.5)
        d.frame()
        #expect(d.rt.state.ids("g1") == [])
        #expect(d.rt.state.ids("g2") == ["x1", "x2"])
    }

    @Test("Runtime keyboard lift, move, commit, Escape, and Alt+Arrows with live ARIA")
    func runtimeKeyboardLiftMoveCommitEscapeAndAltArrowsWithLiveAria() {
        let app = GroupedApp(
            groups: [
                GroupModel(
                    id: "g1",
                    label: "First",
                    collapsed: false,
                    items: [
                        Card(id: "k1", label: "One", height: 32.0),
                        Card(id: "k2", label: "Two", height: 32.0),
                    ]
                ),
                GroupModel(id: "g2", label: "Second", collapsed: false, items: []),
            ],
            sortable: SortableState(),
            keyboardMode: .standard,
            scrollable: false
        )

        let d = Self.groupedRuntime(app, Vec2(240, 300))

        // Focus k1 via Tab.
        d.key(KeyEvent(key: .tab))
        d.frame()

        // Space lifts k1 and announces pickup.
        d.key(KeyEvent(key: .text(" ")))
        d.frame()
        #expect(d.rt.state.sortable.keyboardLiftedId == "k1")
        #expect(d.lastAnnouncement?.contains("Picked up One") == true,
                "lift should emit polite ARIA announcement: \(String(describing: d.lastAnnouncement))")

        // ArrowDown twice: (g1, 0) -> (g1, 1) -> empty (g2, 0)!
        d.key(KeyEvent(key: .arrowDown))
        d.frame()
        d.key(KeyEvent(key: .arrowDown))
        d.frame()
        #expect(d.rt.state.sortable.target == SortableTarget(group: "g2", index: 0, gap: 0, onHeader: false))

        // Enter commits k1 into empty group g2 and announces drop.
        d.key(KeyEvent(key: .enter))
        d.frame()
        #expect(d.rt.state.sortable.phase == .idle)
        #expect(d.rt.state.ids("g1") == ["k2"])
        #expect(d.rt.state.ids("g2") == ["k1"])
        #expect(d.lastAnnouncement?.contains("Dropped One in Second") == true,
                "drop should emit polite ARIA announcement: \(String(describing: d.lastAnnouncement))")

        // Lift k1 (still focused!), ArrowUp, then Escape cancels cleanly without moving.
        d.key(KeyEvent(key: .enter))
        d.frame()
        #expect(d.rt.state.sortable.keyboardLiftedId == "k1")
        d.key(KeyEvent(key: .arrowUp))
        d.frame()
        d.key(KeyEvent(key: .escape))
        d.frame()
        #expect(d.rt.state.sortable.phase == .idle)
        #expect(d.rt.state.ids("g2") == ["k1"], "Escape cancels without moving")
        #expect(d.lastAnnouncement?.contains("Reorder cancelled") == true,
                "cancel should emit polite ARIA announcement: \(String(describing: d.lastAnnouncement))")

        // Direct Alt+ArrowUp moves k1 immediately back into g1 at index 1 with announcement!
        d.key(KeyEvent(key: .arrowUp, mods: Mods(alt: true)))
        d.frame()
        #expect(d.rt.state.ids("g1") == ["k2", "k1"])
        #expect(d.rt.state.ids("g2") == [])
        #expect(d.lastAnnouncement?.contains("Moved One to First") == true,
                "Alt+Up should emit polite ARIA announcement: \(String(describing: d.lastAnnouncement))")
    }

    @Test("Runtime AltArrowsOnly mode preserves Space/Enter and exposes a11y actions")
    func runtimeAltArrowsOnlyModePreservesSpaceEnterAndExposesA11yActions() {
        let app = GroupedApp(
            groups: [
                GroupModel(
                    id: "g1",
                    label: "Tasks",
                    collapsed: false,
                    items: [
                        Card(id: "a", label: "First", height: 32.0),
                        Card(id: "b", label: "Second", height: 32.0),
                    ]
                )
            ],
            sortable: SortableState(),
            keyboardMode: .altArrowsOnly,
            scrollable: false
        )

        let d = Self.groupedRuntime(app, Vec2(240, 200))

        // Focus first item.
        d.key(KeyEvent(key: .tab))
        d.frame()

        // Bare Space and Enter do NOT enter lift mode in AltArrowsOnly mode.
        d.key(KeyEvent(key: .text(" ")))
        d.key(KeyEvent(key: .enter))
        d.frame()
        #expect(d.rt.state.sortable.phase == .idle)

        // Custom actions advertise "Move down" on first item and "Move up" on second item.
        let tree = d.rt.accessibilitySnapshot()
        func find(_ node: AccessibilityNode, _ id: String) -> AccessibilityNode? {
            if node.id == id { return node }
            for c in node.children {
                if let hit = find(c, id) { return hit }
            }
            return nil
        }
        func actionsOf(_ id: String) -> [String] {
            find(tree, itemKey("board", id))?.customActions.map(\.description) ?? []
        }
        #expect(actionsOf("a") == ["Move down"])
        #expect(actionsOf("b") == ["Move up"])

        // Alt+ArrowDown still reorders immediately.
        d.key(KeyEvent(key: .arrowDown, mods: Mods(alt: true)))
        d.frame()
        #expect(d.rt.state.ids("g1") == ["b", "a"])
    }

    @Test("Existing Reorder and SidebarRow.reorder remain compatible")
    func existingReorderAndSidebarRowReorderRemainCompatible() {
        struct SidebarApp {
            var items: [String]
            var reorder: Reorder<Int>
        }
        let app = SidebarApp(items: ["Alpha", "Beta", "Gamma"], reorder: Reorder<Int>().gap(2.0).landing(.halfRow))
        let rt = Runtime(state: app, viewport: Vec2(220, 200), systemDark: true) { s, _ in
            let k = Kit.neutral(dark: true)
            let count = s.items.count
            return col().size(220.0, 200.0).gap(2.0).children(
                s.items.enumerated().map { i, label in
                    SidebarRow<SidebarApp>(key: "row-\(i)", title: label)
                        .reorder(\.reorder, id: i, index: i, count: count) { s, from, to in
                            let item = s.items.remove(at: from)
                            s.items.insert(item, at: to)
                        }
                        .build(k)
                }
            )
        }
        let d = Driver(rt)
        d.frame()
        #expect(rt.state.reorder.dragging() == nil)
        #expect(rt.state.items == ["Alpha", "Beta", "Gamma"])
    }
}
#endif
