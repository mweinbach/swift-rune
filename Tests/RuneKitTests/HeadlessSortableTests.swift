import Foundation
import Testing
import Rune
import RuneKit

@Suite("Headless sortable behavior")
struct HeadlessSortableTests {
    private typealias State = Headless.SortableState
    private typealias Effect = Headless.SortableEffect

    private var items: [SortableItemBounds] {
        ["a", "b", "c", "d"].enumerated().map { i, id in
            SortableItemBounds(id, index: i, rect: SIMD4(0, Float(i * 40), 200, 40))
                .acceptsDropOnto(id == "b")
        }
    }

    @Test func pointerSlopCommitAndOneShotSuppression() {
        var state = State()
        state.step(.pointerDown(itemIds: ["b"], index: 1, pointer: Vec2(60, 55)))
        #expect(!state.isDragging)
        state.step(.pointerMove(pointer: Vec2(62, 58), items: items))
        #expect(state.draggedIds.isEmpty)
        #expect(state.step(.pointerUp()).isEmpty)
        let consumedTap = state.takeSwallowClick()
        #expect(!consumedTap)
        state.step(.pointerDown(itemIds: ["b"], index: 1, pointer: Vec2(60, 55)))
        state.step(.pointerMove(pointer: Vec2(60, 59), items: items))
        #expect(state.isDragging)
        #expect(state.draggedIds == ["b"])
        state.step(.pointerMove(pointer: Vec2(60, 170), items: items))
        #expect(state.target == .init(index: 3))
        let effects = state.step(.pointerUp())
        #expect(Array(effects) == [.commitMove(.init(itemIds: ["b"], toIndex: 3))])
        #expect(state.phase == .idle)
        let consumed = state.takeSwallowClick()
        #expect(consumed)
        let consumedAgain = state.takeSwallowClick()
        #expect(!consumedAgain)
    }

    @Test func crossAxisBoundsAndCancelRestoreOrder() {
        for cancelled in [false, true] {
            var state = State().cancelOutsideCross(20)
            state.step(.pointerDown(itemIds: ["a", "b"], group: "original", index: 0, pointer: Vec2(15, 20)))
            state.step(.pointerMove(pointer: Vec2(35, 90), items: items))
            #expect(state.target == .init(index: 0))
            state.step(.pointerMove(pointer: Vec2(36, 140), items: items))
            #expect(state.isDragging)
            #expect(state.target == nil)
            if cancelled {
                state.step(.pointerMove(pointer: Vec2(10, 140), items: items))
                #expect(state.target?.index == 2)
            }
            let effects = state.step(.pointerUp(cancelled: cancelled))
            #expect(Array(effects) == [.restoreOrder(itemIds: ["a", "b"], originGroup: "original", originIndex: 0)])
            let consumed = state.takeSwallowClick()
            #expect(consumed)
        }
    }

    @Test func dropOntoBandAndNearestGroupUsePostRemovalIndices() {
        var state = State().dropOntoFraction(0.5)
        state.step(.pointerDown(itemIds: ["a"], index: 0, pointer: Vec2(30, 20)))
        state.step(.pointerMove(pointer: Vec2(30, 49), items: items))
        #expect(state.target == .init(index: 0))
        for edge in [Float(50), 60, 70] {
            state.step(.pointerMove(pointer: Vec2(30, edge), items: items))
            #expect(state.target == .init(index: 0, dropOnto: "b"))
        }
        let effects = state.step(.pointerUp())
        #expect(Array(effects) == [.commitDropOnto(.init(itemIds: ["a"], targetId: "b"))])

        let groups = [
            SortableItemBounds("right", index: 1, rect: SIMD4(30, 70, 20, 50)).group("low"),
            SortableItemBounds("top", index: 0, rect: SIMD4(0, 0, 40, 50)).group("high"),
            SortableItemBounds("left", index: 0, rect: SIMD4(0, 70, 20, 50)).group("low").acceptsDropOnto()
        ]
        func target(_ point: Vec2, _ moved: [String] = ["top"]) -> Headless.SortableTarget? {
            resolveSortableTarget(groups, draggedIds: moved, pointer: point, axis: .horizontal, dropOntoFraction: 1)
        }
        #expect(target(Vec2(10, 62)) == .init(group: "low", index: 0, dropOnto: "left"))
        #expect(target(Vec2(10, 53)) == .init(group: "high", index: 0))
        #expect(target(Vec2(9, 80), ["left"]) == .init(group: "low", index: 0))
        #expect(target(Vec2(35, 80)) == .init(group: "low", index: 1))
        #expect(target(Vec2(40, 80)) == .init(group: "low", index: 2))
    }

    @Test func everySmallSubsetMovesInSourceOrderAndNoopDetectionAgrees() {
        let input = ["a", "b", "c", "d", "e"]
        for bits in 0..<32 {
            let ids = input.indices.filter { bits & (1 << $0) != 0 }.map { input[$0] }
            for destination in 0...6 {
                var expected = input.filter { !ids.contains($0) }
                expected.insert(contentsOf: ids, at: min(expected.count, destination))
                var actual = input
                let movedIds = ids.reversed() + ["missing"]
                let changed = applyMultiMove(&actual, idOf: { $0 }, movedIds: movedIds, toIndex: destination)
                #expect(actual == expected)
                #expect(changed == (expected != input))
                #expect(isMultiMoveNoop(input, movedIds: movedIds, toIndex: destination) == !changed)
            }
        }
        var actual = input
        let changed = applySingleMove(&actual, from: 0, to: 99)
        #expect(changed && actual == ["b", "c", "d", "e", "a"])
        let invalid = applySingleMove(&actual, from: 99, to: 0)
        #expect(!invalid)
    }

    @Test func keyboardLiftDropAndCancelAnnounceAndFocusInOrder() {
        var state = State()
        func send(_ key: Key, mods: Mods = .none) -> (Bool, [Effect]) {
            let (handled, effects) = state.handleKey(KeyEvent(key: key, mods: mods), itemId: "b",
                                                      label: "Beta", group: "work", index: 1, len: 4)
            return (handled, Array(effects))
        }
        #expect(send(.text(" ")).0)
        #expect(state.isKeyboardLifted)
        #expect(state.lastAnnouncement?.hasPrefix("Picked up Beta, position 2 of 4.") == true)
        #expect(!send(.arrowRight).0)
        #expect(send(.arrowDown).0)
        #expect(state.target == .init(group: "work", index: 2))
        #expect(send(.end).0)
        #expect(send(.arrowDown).1.isEmpty)
        #expect(send(.enter).1 == [
            .commitMove(.init(itemIds: ["b"], toGroup: "work", toIndex: 3)),
            .focusItem("b"), .announce("Dropped Beta at position 4 of 4.")
        ])
        #expect(!state.isKeyboardLifted)
        #expect(send(.space).0)
        #expect(send(.home).0)
        #expect(send(.escape).1 == [
            .restoreOrder(itemIds: ["b"], originGroup: "work", originIndex: 1),
            .focusItem("b"), .announce("Reorder cancelled. Beta restored to position 2 of 4.")
        ])
        state = State().axis(.horizontal).keyboardMode(.altArrowsOnly)
        #expect(!send(.space).0)
        #expect(!send(.arrowUp, mods: Mods(alt: true)).0)
        #expect(!send(.arrowLeft, mods: Mods(alt: true, logo: true)).0)
        #expect(send(.arrowLeft, mods: Mods(alt: true)).1 == [
            .commitMove(.init(itemIds: ["b"], toGroup: "work", toIndex: 0)),
            .focusItem("b"), .announce("Moved Beta to position 1 of 4.")
        ])
        state = state.keyboardMode(.disabled)
        #expect(!send(.arrowRight, mods: Mods(alt: true)).0)
    }

    @Test func autoScrollUsesMeasuredTimeAndBoundsIrregularTicks() throws {
        let config = AutoScrollConfig()
        #expect(config.interval == .zero)
        #expect(!config.edgeZone(.infinity).isEnabled)
        #expect(config.interval(.microseconds(300)).interval == .microseconds(300))
        #expect(config.interval(.milliseconds(4)).framePaced().interval == .zero)
        func step(_ y: Float, _ offset: Float, _ duration: Float, _ cfg: AutoScrollConfig = .init()) -> AutoScrollStep? {
            computeAutoScroll(y, viewportTop: 0, viewportHeight: 200, scrollOffset: offset,
                              maxScroll: 300, dt: duration, config: cfg)
        }
        #expect(step(100, 50, 0.016) == nil)
        #expect(step(0, 50, 0.016, .disabled()) == nil)
        #expect(step(0, 0, 0.016) == nil)
        #expect(step(210, 50, .infinity) == nil)
        let afterPause = try #require(step(210, 50, 1))
        #expect(afterPause.velocity == 600)
        #expect(afterPause.nextOffset == 80)
        #expect(step(210, 295, 0.05)?.nextOffset == 300)
        #expect(step(210, -10, 0.05)?.nextOffset == 30)
        #expect(step(0, 400, 0.05)?.nextOffset == 270)
        var state = State().axis(.horizontal)
        state.step(.pointerDown(itemIds: ["a"], index: 0, pointer: .zero))
        state.step(.pointerMove(pointer: Vec2(210, 50), items: items, scrollOffset: 50))
        func tick(_ now: Double) -> [Effect] {
            Array(state.step(.autoScrollTick(now: now, viewportStart: 0, viewportExtent: 200,
                                            maxScroll: 300, items: items)))
        }
        #expect(tick(0).isEmpty)
        #expect(tick(1) == [.scrollTo(80)])
        #expect(tick(1).isEmpty)
        state.cancel()
        #expect(tick(2).isEmpty)
    }

    @Test @MainActor func ariaListAndGrabbedItem() throws {
        let rt = Runtime(state: (), viewport: Vec2(200, 80)) { _, _ in
            ariaSortableList(col().key("tasks"), label: "Tasks", orientation: .vertical)
                .child(ariaSortableItem(row().key("one").size(100, 24), label: "One", index: 0, count: 2, grabbed: true))
                .child(ariaSortableItem(row().key("two").size(100, 24), label: "Two", index: 1, count: 2, grabbed: false))
        }
        rt.frame(at: 0)
        let tree = rt.accessibilitySnapshot()
        func find(_ node: AccessibilityNode, _ id: String) -> AccessibilityNode? {
            if node.id == id { return node }
            for child in node.children {
                if let match = find(child, id) { return match }
            }
            return nil
        }
        let list = try #require(find(tree, "tasks"))
        let item = try #require(find(tree, "one"))
        #expect(list.role == .list)
        #expect(list.orientation == .vertical)
        #expect(list.label == "Tasks")
        #expect(item.role == .listItem)
        // Swift snapshots are zero-indexed. The exported tree is one-indexed.
        #expect(item.positionInSet == 0 && item.sizeOfSet == 2)
        let json = rt.accessibilityJSON(pretty: false)
        #expect(json.contains(#""position":1"#))
        #expect(json.contains(#""setSize":2"#))
        #expect(item.isFocusable)
        #expect(item.roleDescription == "reorderable item, grabbed")
        #expect(find(tree, "two")?.roleDescription == nil)
        var tx = Tx()
        announceSortable(&tx, "Picked up One")
        #expect(tx.requested().announcement()?.text == "Picked up One")
        #expect(tx.requested().announcement()?.politeness == .polite)
    }
}
