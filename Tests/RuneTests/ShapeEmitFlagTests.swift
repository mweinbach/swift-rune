import Testing
@testable import Rune

@Suite("Shape retention geometry flags")
@MainActor
struct ShapeEmitFlagTests {
    private func emit(_ shape: Shape, snapping: Bool = true) -> ShapeEmitFlags {
        let runtime = Runtime(state: (), viewport: Vec2(80, 60), pixelScale: 1) { _, _ in el() }
        let context = ShapePaintContext(
            drawFrac: 1, shapeTrim: nil, scale: 1, sc: Vec2(1, 1), nonScalingStrokes: false,
            shapeStill: snapping, canSnap: true, exactEdgesPx: SIMD4(10, 20, 70, 50),
            rigidPx: .zero, rectPx: SIMD4(10, 20, 60, 30),
            effRect: MotionRect(left: 10, top: 20, right: 70, bottom: 50), directTurn: nil,
            localOpacity: 1, activeClip: SIMD4(0, 0, 50, 40), activeFade: SIMD4(1, 2, 3, 4),
            pressTint: (nil, 0), shapeSnapShift: .zero)
        var instances: [RenderInstance] = []
        var marks: [UInt32] = []

        return runtime.emitShape(shape, context: context, instances: &instances, marks: &marks)
    }

    @Test func subpixelSegmentsAndWindowRects() {
        let line = Shape().segment(Vec2(3.14, 1), Vec2(8, 12.3), width: 1.3, cap: .round, color: .white)
        #expect(emit(line) == ShapeEmitFlags())
        #expect(emit(line, snapping: false) == ShapeEmitFlags(unquantizedTri: true, unshiftable: true))
        let unit = Shape().segment(Vec2(1, 1), Vec2(2, 2), width: 2, cap: .round, color: .white)
        #expect(emit(unit, snapping: false) == ShapeEmitFlags(unquantizedTri: true))
        let rect = Shape().rect([1, 2, 3, 4], color: .white)
        #expect(emit(rect) == ShapeEmitFlags(unshiftable: true))
        #expect(emit(rect, snapping: false) == ShapeEmitFlags(unquantizedTri: true))
    }

    @Test func inactiveFixedSlotDoesNotBlockReuse() {
        let inactive = Shape().withFixedArity().rect([1, 2, 3, 4], color: .transparent)
        #expect(emit(inactive, snapping: false) == ShapeEmitFlags())
    }
}
