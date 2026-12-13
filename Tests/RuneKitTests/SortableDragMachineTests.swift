#if !RuneKitCoreOnly || RuneKitSortable
import Testing
import Rune
@testable import RuneKit

@Suite("Sortable measured drag and frame pacing")
struct SortableDragMachineTests {
    private func layout() -> SortableLayout {
        let rows: [SortableItemLayout] = [
            .init(id: "a", label: "First", rect: SIMD4(0, 0, 200, 24)),
            .init(id: "b", label: "Tall", rect: SIMD4(0, 28, 200, 100)),
            .init(id: "c", label: "Last", rect: SIMD4(0, 132, 200, 40))
        ]
        return SortableLayout(groups: [.init(id: nil, label: "", headerRect: nil,
                                              bodyRect: SIMD4(0, 0, 200, 172), collapsed: false, items: rows)])
    }

    private var down: SortableEvent {
        .pointerDown(itemId: "a", itemLabel: "First", group: nil, index: 0,
                     point: Vec2(30, 10), grabOffset: Vec2(30, 10))
    }

    @Test func framePacingAppliesMeasuredTimeAndHorizontalLimits() throws {
        let config = AutoScrollConfig().edgeZone(40)
        let viewport = SIMD4<Float>(10, 100, 200, 200)
        func scroll(_ dt: Float) -> AutoScrollStep? {
            computeAutoScroll(config, pointerY: 300, viewportRect: viewport, scrollOffset: 50,
                              maxScroll: 300, dtSecs: dt)
        }
        #expect(scroll(0) == nil)
        #expect(scroll(-1) == nil)
        #expect(scroll(.nan) == nil)
        #expect(canAutoScroll(config, pointerY: 300, viewportRect: viewport, scrollOffset: 50, maxScroll: 300))
        #expect(!canAutoScroll(config, pointerY: 300, viewportRect: viewport, scrollOffset: 300, maxScroll: 300))
        let sixty = try #require(scroll(1 / 60))
        let oneTwenty = try #require(scroll(1 / 120))
        let twoForty = try #require(scroll(1 / 240))
        #expect(sixty.nextOffset == 60)
        #expect(oneTwenty.nextOffset == 55)
        #expect(twoForty.nextOffset == 52.5)
        #expect(twoForty.repeatAfter == .zero)
        func horizontal(_ x: Float, _ current: Float) -> AutoScrollStep? {
            computeAutoScrollAxis(config, pointer: x, viewportStart: 10, viewportExtent: 200,
                                  scrollOffset: current, maxScroll: 150, dtSecs: 1 / 120)
        }
        #expect(horizontal(210, 20)?.nextOffset == 25)
        #expect(horizontal(10, 20)?.nextOffset == 15)
        #expect(horizontal(10, 0) == nil)
        #expect(horizontal(210, 150) == nil)
        let reference = DragAutoScroll(edgeZone: 40, maxSpeed: 600).minSpeed(60).maxZoneFraction(0.4)
        for x in stride(from: Float(-8), through: 230, by: 0.5) {
            let speed = autoScrollVelocity(config, pointer: x, viewportStart: 10, viewportExtent: 200,
                                           scrollOffset: 50, maxScroll: 150)
            #expect((speed ?? 0) == reference.speed(x, edgeStart: 10, edgeEnd: 210))
        }

        var state = SortableState().autoScroll(config)
        func dt(_ t: Double, _ edge: Bool = true) -> Float {
            state.stepAutoScrollClock(t, inEdgeZone: edge)
        }
        #expect(dt(1) == 0)
        #expect(dt(1) == 0)
        #expect(abs(dt(1 + 1 / 120) - 1 / 120) < 0.00001)
        #expect(dt(2.5) == 0.05)
        #expect(dt(2.6, false) == 0)
        #expect(dt(5) == 0)
        #expect(dt(4.8) == 0)
        #expect(dt(.infinity) == 0)
        #expect(dt(8) == 0)
        var source = layout()
        source.viewportRect = viewport
        source.scrollOffset = 20
        source.maxScroll = 300
        state.step(down, layout: source)
        let effects = state.step(.pointerMove(point: Vec2(50, 295), dtSecs: 0, repeat: false), layout: source)
        #expect(Array(effects) == [.dragRepeatAfter(.zero)])
    }

    @Test func liftShiftAndGhostFollowScroll() {
        var source = layout()
        source.scrollOffset = 10
        var state = SortableState().cancelOutsideX(80)
        state.step(down, layout: source)
        #expect(state.liftOffset == nil && state.ghostPosition == nil)
        source.scrollOffset = 35
        state.step(.pointerMove(point: Vec2(55, 90), dtSecs: 0, repeat: false), layout: source)
        #expect(state.draggedRect == SIMD4(0, 0, 200, 24))
        #expect(state.ghostPosition == Vec2(25, 80))
        #expect(state.liftOffset == 105)
        #expect(state.itemShift(group: nil, index: 0, gap: 4) == 105)
        #expect(state.itemShift(group: nil, index: 1, gap: 4) == -28)
        #expect(state.itemShift(group: nil, index: 2, gap: 4) == 0)
        state.step(.pointerMove(point: Vec2(200, 90), dtSecs: 0, repeat: false), layout: source)
        #expect(state.target == nil)
        #expect(state.itemShift(group: nil, index: 0, gap: 4) == 105)
        #expect(state.itemShift(group: nil, index: 1, gap: 4) == 0)
        state.cancel()
        #expect(state.draggedRect == nil && state.liftOffset == nil && state.ghostPosition == nil)
        #expect(state.itemShift(group: nil, index: 0, gap: 4) == 0)
    }

    @Test func groupedShiftAndMissingRectRecovery() {
        var source = layout()
        source.groups[0].id = "a-group"
        source.groups.append(.init(id: "b-group", label: "Destination", headerRect: nil,
                                   bodyRect: SIMD4(0, 180, 200, 40), collapsed: false,
                                   items: [.init(id: "d", label: "D", rect: SIMD4(0, 180, 200, 40))]))
        var state = SortableState()
        state.step(.pointerDown(itemId: "a", itemLabel: "First", group: "a-group", index: 0,
                                point: Vec2(30, 10), grabOffset: .zero), layout: SortableLayout())
        state.step(.pointerMove(point: Vec2(30, 190), dtSecs: 0, repeat: false), layout: source)
        #expect(state.draggedRect == SIMD4(0, 0, 200, 24))
        #expect(state.itemShift(group: "a-group", index: 1, gap: 4) == -28)
        #expect(state.itemShift(group: "b-group", index: 0, gap: 4) == 28)
        let before = state
        state.step(.pointerMove(point: Vec2(.infinity, 190), dtSecs: 0, repeat: false), layout: source)
        #expect(state == before)
    }

    @Test func multipleIdsResolveContiguousNoopAndDropOntoFallback() {
        let source = SortableLayoutSource(layout: layout(), dropOnto: [[true, true, true]])
        var state = SortableState()
        state.step(down, layout: source.layout)
        state.setPressedDragIds(["a", "b"])
        #expect(state.draggingIds.isEmpty)
        _ = state.stepPointerMove(Vec2(50, 60), dtSecs: 0, isRepeat: false, source: source)
        #expect(state.draggingIds == ["a", "b"])
        #expect(state.isTargetNoop)
        #expect(state.dropOntoTarget == nil)
        #expect(state.itemShift(group: nil, index: 1, gap: 0) == 0)
        state.refreshPointerTarget(Vec2(50, 152), source: source)
        #expect(state.dropOntoTarget == "c")
        #expect(state.target == nil)
        state.refreshPointerTarget(Vec2(50, 152), source: source, allowOnto: false)
        #expect(state.dropOntoTarget == nil)
        #expect(state.target?.index == 1)
        #expect(!state.isTargetNoop)
        let result = state.finishPointerUp(cancelled: false, source: source)
        #expect(result.effects.isEmpty)
        guard case .move(let move) = result.commit else { Issue.record("No group move"); return }
        #expect(move == .init(itemIds: ["a", "b"], toIndex: 1))
        #expect(state.phase == .idle && state.draggingIds.isEmpty)
    }
}
#endif
