#if !RuneKitCoreOnly || RuneKitSortable
import Testing
import Rune
@testable import RuneKit

@Suite("Sortable bounds and drop indicator geometry")
struct SortableBoundsTests {
    func layout(_ x: Float, _ width: Float, _ viewportX: Float = 0, _ viewportWidth: Float = 200) -> SortableLayout {
        let rows = (0..<3).map { i in
            SortableItemLayout(id: "r\(i)", label: "Item", rect: SIMD4(x, Float(i * 40), width, 36))
        }
        let group = SortableGroupLayout(id: nil, label: "", bodyRect: SIMD4(x, 0, width, 116), items: rows)
        return .init(groups: [group], viewportRect: SIMD4(viewportX, 0, viewportWidth, 120), maxScroll: 200)
    }

    @Test func policySanitizationAndSymmetricHorizontalMargins() {
        let initial = SortableState()
        #expect(initial.cancelXPolicy == nil)
        #expect(initial.cancelOutsideX(-5).cancelXPolicy == .startDelta(0))
        #expect(initial.cancelOutsideBoundsX(.nan).cancelXPolicy == .containerBounds(0))
        #expect(initial.cancelOutsideBoundsX(2).cancelOutsideXPolicy(nil).cancelXPolicy == nil)
        #expect(layout(20, 200, 0, 800).horizontalBounds == Vec2(20, 220))
        #expect(layout(0, 500, 10, 200).horizontalBounds == Vec2(10, 210))

        let l = layout(10, 200, 10, 200)
        var s = initial.autoScroll(AutoScrollConfig().edgeZone(30)).cancelOutsideBoundsX(25)
        #expect(s.cancelXPolicy == .containerBounds(25))
        s.step(.pointerDown(itemId: "r0", itemLabel: "Item", group: nil, index: 0,
                            point: Vec2(200, 18), grabOffset: Vec2(190, 18)), layout: l)
        for x: Float in [15, -15, 235] {
            s.step(.pointerMove(point: Vec2(x, 70), dtSecs: 0, repeat: false), layout: l)
            #expect(s.target == SortableTarget(group: nil, index: 1, gap: 2, onHeader: false))
        }
        for x: Float in [-16, 236] {
            s.step(.pointerMove(point: Vec2(180, 105), dtSecs: 0, repeat: false), layout: l)
            #expect(s.target == SortableTarget(group: nil, index: 2, gap: 3, onHeader: false))
            let effects = s.step(.pointerMove(point: Vec2(x, 115), dtSecs: 0.016, repeat: false), layout: l)
            #expect(s.target == nil)
            #expect(effects.isEmpty)
        }
        let up = s.step(.pointerUp(cancelled: false), layout: l)
        #expect(up.isEmpty)
        #expect(s.phase == .idle)
    }

    @Test func noOverlapOrTouchingIsAnEmptyIntersection() {
        let right = layout(300, 100), left = layout(-150, 100), touching = layout(200, 100)
        #expect(right.horizontalBounds == Vec2(300, 200))
        #expect(left.horizontalBounds == Vec2(0, -50))
        #expect(touching.horizontalBounds == Vec2(200, 200))
        let l = layout(10, 200)
        var s = SortableState().cancelOutsideBoundsX(25)
        s.step(.pointerDown(itemId: "r0", itemLabel: "Item", group: nil, index: 0,
                            point: Vec2(40, 18), grabOffset: Vec2(30, 18)), layout: l)
        for clipped in [right, left, touching] {
            s.step(.pointerMove(point: Vec2(40, 70), dtSecs: 0, repeat: false), layout: l)
            #expect(s.target != nil)
            let effects = s.step(.pointerMove(point: Vec2(200, 115), dtSecs: 0.016, repeat: false), layout: clipped)
            #expect(s.target == nil)
            #expect(effects.isEmpty)
        }
        let up = s.step(.pointerUp(cancelled: false), layout: touching)
        #expect(up.isEmpty)
        #expect(s.phase == .idle)
    }

    @Test func clampAppliesAxisLockBeforeBoundsAndPinsOversizedGhostToOrigin() {
        let bounds = SIMD4<Float>(40, 30, 180, 140)
        func clamped(_ p: Vec2, _ lock: Float?, _ clamp: Bool, _ size: Vec2 = Vec2(100, 32)) -> Vec2 {
            clampGhostWindowPosition(p, lockedX: lock, bounds: bounds, size: size,
                                      options: .init(lockX: lock != nil, clampToViewport: clamp))
        }
        #expect(clamped(Vec2(300, -50), nil, false) == Vec2(300, -50))
        #expect(clamped(Vec2(300, -50), 40, false) == Vec2(40, -50))
        #expect(clamped(Vec2(300, 500), nil, true) == Vec2(120, 138))
        #expect(clamped(Vec2(-20, -10), nil, true) == Vec2(40, 30))
        #expect(clamped(Vec2(320, 500), 48, true, Vec2(120, 32)) == Vec2(48, 138))
        #expect(clamped(Vec2(500, 500), nil, true, Vec2(400, 300)) == Vec2(40, 30))
    }

    @Test func narrowEdgesStayInsideAndInteriorSeparatorsStraddleTheSeam() throws {
        for gap: Float in [0, 1, 1.9, 2, 4, 8] {
            let offset = -1 - gap * 0.5
            #expect(dropIndicatorPinOffset(gap: gap, isListEdge: true) == (gap < 2 ? 0 : offset))
            #expect(dropIndicatorPinOffset(gap: gap, isListEdge: false) == offset)
        }
        for gap: Float in [0, 1, 8] {
            for virtual in [false, true] {
                let model = SortableGhostScrollTests.Model(
                    order: ["r0", "r1", "r2"], presentation: .indicator, host: gap < 2 || virtual ? .embedded : .unscrolled,
                    virtual: virtual, gap: gap, height: 32, origin: Vec2(0, 16)
                )
                let d = SortableGhostScrollTests.Driver(model, viewport: Vec2(240, 200))
                let first = try d.slot(0), second = try d.slot(1)
                let topEdge: Float = gap < 2 ? 0 : -1 - gap * 0.5
                try d.begin(2, to: Vec2(20, first[1] + 4))
                #expect(d.state.sortable.target?.gap == 0)
                let top = try d.rect("wheel-drop-bar")
                #expect(abs(top[1] - first[1] - topEdge) < 0.001)
                #expect(top[3] == 2)
                d.move(Vec2(20, second[1] - 4))
                #expect(d.state.sortable.target?.gap == 1)
                let middle = try d.rect("wheel-drop-bar")
                let expectedMiddle = (first[1] + first[3] + second[1]) * 0.5
                #expect(abs(middle[1] + middle[3] / 2 - expectedMiddle) < 0.001)
                #expect(middle[3] == 2)

                let bottomDriver = SortableGhostScrollTests.Driver(model, viewport: Vec2(240, 200))
                let third = try bottomDriver.slot(2)
                let end = third[1] + third[3]
                try bottomDriver.begin(to: Vec2(20, end - 4))
                #expect(bottomDriver.state.sortable.target?.gap == 3)
                let bottom = try bottomDriver.rect("wheel-drop-bar")
                #expect(abs(bottom[1] + bottom[3] - end + topEdge) < 0.001)
                #expect(bottom[3] == 2)
            }
        }
    }
}
#endif
