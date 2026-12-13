#if !RuneKitCoreOnly || RuneKitSortable
import Testing
import Rune
import RuneKit

// Port of upstream `crates/rune-kit/src/sortable/machine_tests.rs` (4f64f825d).

@Suite("SortableList state machine (upstream 4f64f825d machine_tests.rs)")
struct Sync3355KitSortableMachineTests {
    private func item(_ id: String, _ label: String, _ y: Float, _ h: Float) -> SortableItemLayout {
        SortableItemLayout(id: id, label: label, rect: SIMD4<Float>(0.0, y, 200.0, h))
    }

    private func mixedHeightFlatLayout() -> SortableLayout {
        // 0: y=0..24 (mid=12), 1: y=28..128 (mid=78), 2: y=132..172 (mid=152)
        SortableLayout(
            groups: [
                SortableGroupLayout(
                    id: nil,
                    label: "",
                    headerRect: nil,
                    bodyRect: SIMD4<Float>(0.0, 0.0, 200.0, 172.0),
                    collapsed: false,
                    items: [
                        item("a", "Short", 0.0, 24.0),
                        item("b", "Tall card", 28.0, 100.0),
                        item("c", "Medium", 132.0, 40.0),
                    ]
                )
            ],
            viewportRect: nil,
            scrollOffset: 0.0,
            maxScroll: 0.0
        )
    }

    private func groupedLayoutWithEmpty() -> SortableLayout {
        SortableLayout(
            groups: [
                SortableGroupLayout(
                    id: "todo",
                    label: "To Do",
                    headerRect: SIMD4<Float>(0.0, 0.0, 200.0, 24.0),
                    bodyRect: SIMD4<Float>(0.0, 28.0, 200.0, 100.0),
                    collapsed: false,
                    items: [
                        item("t1", "Alpha", 28.0, 36.0), // mid = 46
                        item("t2", "Beta", 68.0, 60.0), // mid = 98
                    ]
                ),
                SortableGroupLayout(
                    id: "empty",
                    label: "In Progress",
                    headerRect: SIMD4<Float>(0.0, 140.0, 200.0, 24.0),
                    bodyRect: SIMD4<Float>(0.0, 168.0, 200.0, 40.0),
                    collapsed: false,
                    items: []
                ),
                SortableGroupLayout(
                    id: "done",
                    label: "Done",
                    headerRect: SIMD4<Float>(0.0, 220.0, 200.0, 24.0),
                    bodyRect: SIMD4<Float>(0.0, 248.0, 200.0, 84.0),
                    collapsed: false,
                    items: [
                        item("d1", "Gamma", 248.0, 84.0), // mid = 290
                    ]
                ),
            ],
            viewportRect: nil,
            scrollOffset: 0.0,
            maxScroll: 0.0
        )
    }

    private func move(_ y: Float, x: Float = 50.0, dt: Float = 0.0) -> SortableEvent {
        .pointerMove(point: Vec2(x, y), dtSecs: dt, repeat: false)
    }

    private func hasAnnouncement(_ fx: [SortableEffect], containing needle: String) -> Bool {
        fx.contains { if case .announce(let m) = $0 { return m.contains(needle) } else { return false } }
    }

    @Test("Mixed-height midpoints reorder down and up")
    func mixedHeightMidpointReorderDownAndUp() {
        let layout = mixedHeightFlatLayout()
        var state = SortableState()

        // Drag short item 0 (h=24) past tall item 1 (h=100, mid=78).
        state.step(
            .pointerDown(itemId: "a", itemLabel: "Short", group: nil, index: 0, point: Vec2(50, 12), grabOffset: Vec2(50, 12)),
            layout: layout
        )
        // Inside slop (<4pt): stays pressed.
        state.step(move(14.0), layout: layout)
        #expect(!state.isActive)

        // At y=77 (just above tall card's midpoint 78): target stays index 0 (no-op).
        state.step(move(77.0), layout: layout)
        #expect(state.target == SortableTarget(group: nil, index: 0, gap: 1, onHeader: false))

        // At y=79 (crossed tall card's midpoint 78): target moves to index 1, visual gap 2.
        state.step(move(79.0), layout: layout)
        #expect(state.target == SortableTarget(group: nil, index: 1, gap: 2, onHeader: false))

        // At y=153 (crossed medium item 2's midpoint 152): target moves to index 2, visual gap 3.
        state.step(move(153.0), layout: layout)
        #expect(state.target == SortableTarget(group: nil, index: 2, gap: 3, onHeader: false))

        // Release commits (0 -> 2).
        var effects = state.step(.pointerUp(cancelled: false), layout: layout).array
        #expect(effects == [.commit(SortableMove(itemId: "a", fromGroup: nil, fromIndex: 0, toGroup: nil, toIndex: 2))])
        #expect(state.phase == .idle)

        // Dragging upward: item 2 (mid=152) above item 1's midpoint (78) lands at index 1 (gap 1).
        state.step(
            .pointerDown(itemId: "c", itemLabel: "Medium", group: nil, index: 2, point: Vec2(50, 152), grabOffset: Vec2(50, 20)),
            layout: layout
        )
        state.step(move(77.0), layout: layout)
        #expect(state.target == SortableTarget(group: nil, index: 1, gap: 1, onHeader: false))
        effects = state.step(.pointerUp(cancelled: false), layout: layout).array
        #expect(effects == [.commit(SortableMove(itemId: "c", fromGroup: nil, fromIndex: 2, toGroup: nil, toIndex: 1))])
    }

    @Test("Cross-group pointer moves into an empty group, onto headers, and into collapsed groups")
    func crossGroupPointerMovesEmptyGroupHeaderAndCollapsed() {
        var layout = groupedLayoutWithEmpty()
        var state = SortableState()
        let pressT1 = SortableEvent.pointerDown(
            itemId: "t1", itemLabel: "Alpha", group: "todo", index: 0, point: Vec2(50, 40), grabOffset: Vec2(50, 12)
        )

        // 1. Drag from "todo" into empty group "empty".
        state.step(pressT1, layout: layout)
        state.step(move(185.0), layout: layout)
        #expect(state.target == SortableTarget(group: "empty", index: 0, gap: 0, onHeader: false))
        var effects = state.step(.pointerUp(cancelled: false), layout: layout).array
        #expect(effects == [.commit(SortableMove(itemId: "t1", fromGroup: "todo", fromIndex: 0, toGroup: "empty", toIndex: 0))])

        // 2. Drag from "todo" onto "done" group's header -> appends at index 1 with onHeader = true.
        state.step(pressT1, layout: layout)
        state.step(move(232.0), layout: layout)
        #expect(state.target == SortableTarget(group: "done", index: 1, gap: 1, onHeader: true))
        effects = state.step(.pointerUp(cancelled: false), layout: layout).array
        #expect(effects == [.commit(SortableMove(itemId: "t1", fromGroup: "todo", fromIndex: 0, toGroup: "done", toIndex: 1))])

        // 3. Dragging item 1 of "todo" upward onto its OWN header lands at index 0 (start of "todo").
        state.step(
            .pointerDown(itemId: "t2", itemLabel: "Beta", group: "todo", index: 1, point: Vec2(50, 98), grabOffset: Vec2(50, 30)),
            layout: layout
        )
        state.step(move(10.0), layout: layout)
        #expect(state.target == SortableTarget(group: "todo", index: 0, gap: 0, onHeader: false))
        state.cancel()

        // 4. Collapsed target group appends on drop.
        layout.groups[2].collapsed = true
        state.step(pressT1, layout: layout)
        state.step(move(232.0), layout: layout)
        #expect(state.target == SortableTarget(group: "done", index: 1, gap: 1, onHeader: true))
    }

    @Test("Keyboard lift steps across groups, commits, and cancels with ARIA announcements")
    func keyboardLiftStepAcrossGroupsCommitAndCancelWithAriaAnnouncements() {
        let layout = groupedLayoutWithEmpty()
        var state = SortableState()
        let lift = SortableEvent.keyboardLift(itemId: "t1", itemLabel: "Alpha", group: "todo", index: 0)

        // Lift "Alpha" at (todo, 0).
        let liftFx = state.step(lift, layout: layout).array
        #expect(state.keyboardLiftedId == "t1")
        #expect(liftFx.count == 1 && hasAnnouncement(liftFx, containing: "Picked up Alpha in To Do, position 1 of 2"))

        // Step 1: down within "todo" -> index 1.
        var fx = state.step(.keyboardStep(.down), layout: layout).array
        #expect(state.target == SortableTarget(group: "todo", index: 1, gap: 2, onHeader: false))
        #expect(hasAnnouncement(fx, containing: "Alpha, To Do, position 2 of 2"))

        // Step 2: cross group boundary into EMPTY group "empty" -> index 0!
        fx = state.step(.keyboardStep(.down), layout: layout).array
        #expect(state.target == SortableTarget(group: "empty", index: 0, gap: 0, onHeader: false))
        #expect(hasAnnouncement(fx, containing: "In Progress, position 1 of 1"))

        // Step 3: cross into "done" -> index 0 (before Gamma).
        state.step(.keyboardStep(.down), layout: layout)
        #expect(state.target == SortableTarget(group: "done", index: 0, gap: 0, onHeader: false))

        // Commit drops Alpha into "done" at index 0 with focus + scrollIntoView + announce.
        let commitFx = state.step(.keyboardCommit, layout: layout).array
        #expect(state.phase == .idle)
        #expect(commitFx.contains(.commit(SortableMove(itemId: "t1", fromGroup: "todo", fromIndex: 0, toGroup: "done", toIndex: 0))))
        #expect(commitFx.contains(.focus("t1")))
        #expect(hasAnnouncement(commitFx, containing: "Dropped Alpha in Done, position 1 of 2"))

        // Lift again, step down, then cancel (Escape) -> no commit, cancel announcement emitted.
        state.step(lift, layout: layout)
        state.step(.keyboardStep(.down), layout: layout)
        let cancelFx = state.step(.cancel, layout: layout).array
        #expect(state.phase == .idle)
        #expect(!cancelFx.contains { if case .commit = $0 { return true } else { return false } })
        #expect(cancelFx.count == 1)
        #expect(hasAnnouncement(cancelFx, containing: "Reorder cancelled") && hasAnnouncement(cancelFx, containing: "Alpha"))
    }

    @Test("Keyboard direct move crosses into an empty group and announces")
    func keyboardDirectMoveCrossesIntoEmptyGroupAndAnnounces() {
        let layout = groupedLayoutWithEmpty()
        var state = SortableState()

        // Alt+Down on the last item of "todo" ("Beta", index 1) crosses directly into empty "empty" at index 0!
        let fx = state.step(
            .keyboardDirectMove(itemId: "t2", itemLabel: "Beta", group: "todo", index: 1, step: .down),
            layout: layout
        ).array
        #expect(fx.contains(.commit(SortableMove(itemId: "t2", fromGroup: "todo", fromIndex: 1, toGroup: "empty", toIndex: 0))))
        #expect(hasAnnouncement(fx, containing: "Moved Beta to In Progress, position 1 of 1"))
    }

    @Test("Edge auto-scroll velocity scales, clamps, and stops")
    func edgeAutoScrollVelocityScalingClampingAndStop() throws {
        let cfg = AutoScrollConfig()
            .edgeZone(40.0)
            .minSpeed(60.0)
            .maxSpeed(600.0)
            .interval(.milliseconds(16))
        let vp = SIMD4<Float>(0.0, 100.0, 200.0, 200.0) // y in 100..300
        func scroll(_ cfg: AutoScrollConfig, _ y: Float, _ offset: Float) -> AutoScrollStep? {
            computeAutoScroll(cfg, pointerY: y, viewportRect: vp, scrollOffset: offset, maxScroll: 300.0, dtSecs: 0.016)
        }

        // Centre dead zone (y = 200): no scroll.
        #expect(scroll(cfg, 200.0, 50.0) == nil)

        // Near bottom edge (y = 280 -> 20pt from bottom, halfway into 40pt zone) scrolls down slower than at edge (y = 300).
        let half = try #require(scroll(cfg, 280.0, 50.0), "halfway in bottom edge zone")
        let atEdge = try #require(scroll(cfg, 300.0, 50.0), "at bottom edge")
        let pastEdge = try #require(scroll(cfg, 450.0, 50.0), "past bottom edge")
        #expect(half.velocity > 0.0 && atEdge.velocity > half.velocity)
        #expect(abs(atEdge.velocity - 600.0) < 1e-3)
        #expect(pastEdge.velocity == atEdge.velocity, "velocity clamps at maxSpeed past the viewport edge")

        // Near top edge scrolls up (negative velocity) and clamps at 0.0.
        let up = try #require(scroll(cfg, 100.0, 2.0), "near top edge")
        #expect(up.velocity < 0.0)
        #expect(up.nextOffset == 0.0, "clamps at scroll top 0.0")

        // Already at scroll bounds -> returns nil (stops cleanly).
        #expect(scroll(cfg, 100.0, 0.0) == nil)
        #expect(scroll(cfg, 300.0, 300.0) == nil)

        // Disabled config returns nil.
        #expect(scroll(.disabled(), 300.0, 50.0) == nil)

        // State machine stops emitting scrollTo/dragRepeatAfter once pointerUp or horizontal cancel fires.
        var layout = mixedHeightFlatLayout()
        layout.viewportRect = vp
        layout.scrollOffset = 20.0
        layout.maxScroll = 300.0

        var state = SortableState().autoScroll(cfg).cancelOutsideX(80.0)
        state.step(
            .pointerDown(itemId: "a", itemLabel: "Short", group: nil, index: 0, point: Vec2(50, 120), grabOffset: Vec2(50, 10)),
            layout: layout
        )
        let edgeFx = state.step(move(295.0, dt: 0.016), layout: layout).array
        #expect(edgeFx.contains { if case .scrollTo(let y) = $0 { return y > 20.0 } else { return false } })
        #expect(edgeFx.contains { if case .dragRepeatAfter = $0 { return true } else { return false } })

        // Moving horizontally outside cancelOutsideX clears target and stops auto-scroll.
        let outsideFx = state.step(move(295.0, x: 200.0, dt: 0.016), layout: layout).array
        #expect(state.target == nil)
        #expect(outsideFx.isEmpty)

        // Dropping cancels cleanly.
        let upFx = state.step(.pointerUp(cancelled: false), layout: layout).array
        #expect(upFx.isEmpty)
        #expect(state.phase == .idle)
    }

    @Test("Lost-release observation recovers back to idle")
    func lostReleaseObservationRecoversBackToIdle() {
        let layout = mixedHeightFlatLayout()
        var state = SortableState()
        state.step(
            .pointerDown(itemId: "a", itemLabel: "Short", group: nil, index: 0, point: Vec2(10, 10), grabOffset: Vec2(10, 10)),
            layout: layout
        )
        state.step(move(40.0, x: 10.0), layout: layout)
        #expect(state.isActive)
        // One unheard move is allowed (observer may run before drag).
        state.step(.observePointer(point: Vec2(10, 50)), layout: layout)
        #expect(state.isActive)
        // Second distinct unheard move proves release was lost -> back to idle.
        state.step(.observePointer(point: Vec2(10, 60)), layout: layout)
        #expect(state.phase == .idle)
    }
}
#endif
