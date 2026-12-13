import Testing
@testable import Rune
import RuneMotion

@Suite("Compact mounted-node flags, geometry and layout slots")
struct FlatNodePackingTests {
    typealias Node = Runtime<Int>.FlatNode

    private func node() -> Node {
        let e: El<Int> = el().key("repeated")
        let size = Vec2(73.125, 23.875)
        let local = MotionRect.fromXYWH(3.5, 12.25, size.x, size.y)
        let absolute = local.offsetBy(Vec2(38, 27))
        return Node(index: 37, parentIndex: 11, path: "alpha/repeated", key: "repeated",
                    nodeId: NodeId(17), element: FlatElement(e), localRect: local,
                    unscrolledRect: absolute, targetRect: absolute,
                    zoomedTargetRect: absolute, staticBounds: SIMD4(41.5, 39.25, size.x, size.y),
                    contentSize: Vec2(3, 51), clipRect: .fromXYWH(11, 2, 640, 527),
                    scrollShift: .zero, effectiveInert: false, zOrder: Int.max,
                    enclosingScrollIndex: 4, enclosingVScrollIndex: 4, enclosingHScrollIndex: 3)
    }

    @Test func packingBudgetAndIndicesAreIndependentOfLogicalRowPosition() {
        #expect(MemoryLayout<FlatNodeFlags>.size == 1)
        #expect(MemoryLayout<Node>.stride <= 192)
        var item = node()
        #expect(!item.hasProjectedGeometry && item.cold.isEmpty)
        #expect(item.index == 37 && item.parentIndex == 11 && item.ancestorIndex == 11)
        #expect(item.enclosingScrollIndex == 4)
        #expect(item.enclosingVScrollIndex == 4 && item.enclosingHScrollIndex == 3)
        item.index = 2
        #expect(item.parentIndex == 11 && item.ancestorIndex == nil)
        item.parentIndex = Int.max
        #expect(item.ancestorIndex == nil)
        item.parentIndex = 0
        item.enclosingHScrollIndex = nil
        item.enclosingScrollIndex = 0
        #expect(item.ancestorIndex == 0 && item.enclosingHScrollIndex == nil)
        #expect(item.enclosingVScrollIndex == 4 && item.enclosingScrollIndex == 0)
        #expect(item.zOrder == Int.max)
    }

    @Test func flagChangesDoNotAliasSiblingsOrCommitMarks() {
        var item = node()
        for value in 0..<128 {
            item.isHidden = value & 1 != 0
            item.effectiveInert = value & 2 != 0
            item.authoredInert = value & 4 != 0
            item.flow = value & 8 != 0 ? .rtl : .ltr
            item.mirroredInRtl = value & 16 != 0
            item.screenScale = ScreenScale(nonScalingStrokes: value & 32 != 0, screenText: value & 64 != 0)
            item.damage = .reused
            let preserved = item
            item.isHidden.toggle()
            #expect(preserved.isHidden == (value & 1 != 0) && item.isHidden != preserved.isHidden)
            #expect(item.effectiveInert == (value & 2 != 0) && item.authoredInert == (value & 4 != 0))
            #expect((item.flow == .rtl) == (value & 8 != 0) && item.mirroredInRtl == (value & 16 != 0))
            #expect(item.screenScale.nonScalingStrokes == (value & 32 != 0))
            #expect(item.screenScale.screenText == (value & 64 != 0))
            #expect(item.damage == .reused && item.paintTraits == preserved.paintTraits)
        }
    }

    @Test func projectionCopiesDetachAndRejoinTheOrdinaryPath() {
        var item = node()
        let ordinary = item
        let scale = Float(2.5)
        let natural = item.targetRect.offsetBy(Vec2(5, 7))
        let shifted = item.targetRect.offsetBy(Vec2(-17, -29))
        let zoomed = MotionRect.fromXYWH(19, 31, 215, 108)
        let bounds = SIMD4<Float>(23, 47, 97, 88)
        item.place(target: shifted, unscrolled: ordinary.unscrolledRect,
                   committed: natural, zoomed: zoomed, bounds: bounds)
        item.scrollShift = Vec2(43, 61)
        #expect(item.hasProjectedGeometry)
        let retained = item
        let delta = Vec2(1.25, -3.75)
        item.move(to: shifted.offsetBy(delta), by: delta, parentScale: scale)
        #expect(item.zoomedTargetRect == zoomed.offsetBy(Vec2(delta.x * scale, delta.y * scale)))
        #expect(item.scrollShift == Vec2(43, 61) && item.staticBounds == bounds)
        #expect(item.committedLayoutTarget == natural)
        #expect(retained.targetRect == shifted && retained.zoomedTargetRect == zoomed)
        #expect(!ordinary.hasProjectedGeometry && ordinary.scrollShift == .zero)
        item.place(target: ordinary.targetRect, unscrolled: ordinary.unscrolledRect,
                   committed: ordinary.committedLayoutTarget, zoomed: ordinary.zoomedTargetRect,
                   bounds: ordinary.staticBounds)
        #expect(item.hasProjectedGeometry)
        item.scrollShift = .zero
        #expect(!item.hasProjectedGeometry)
        #expect(retained.scrollShift == Vec2(43, 61))
    }

    @Test func ordinaryFractionalColumnsNeedNoSideTables() {
        let app = Runtime(state: 0, viewport: Vec2(411, 921), pixelScale: 1.5) { _, _ -> El<Int> in
            var rows: El<Int> = col().key("rows").scrollY().size(301.5, 500)
            for index in 0..<32 {
                let cell: El<Int> = row().wFull().h(27.125)
                    .child(el().w(119.25).key("name"))
                    .child(el().key("item"))
                rows = rows.child(cell.key("c\(index)"))
            }
            return rows
        }
        _ = app.frame(at: 0)
        #expect(app.flatNodes.count == 97)
        #expect(app.flatNodes.allSatisfy { !$0.hasProjectedGeometry })
    }
}
