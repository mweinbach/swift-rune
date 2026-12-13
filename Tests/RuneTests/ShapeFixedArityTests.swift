import Testing
@testable import Rune

@Suite("Shape slots and segment painting")
@MainActor
struct ShapeFixedArityTests {
    private func emit(_ shape: Shape, opacity: Float = 1, shift: SIMD2<Float> = .zero) -> [RenderInstance] {
        let runtime = Runtime(state: (), viewport: Vec2(80, 60), pixelScale: 1) { _, _ in el() }
        let context = ShapePaintContext(
            drawFrac: 1, shapeTrim: nil, scale: 1, sc: Vec2(1, 1), nonScalingStrokes: false,
            shapeStill: true, canSnap: true, exactEdgesPx: SIMD4(10, 20, 70, 50),
            rigidPx: .zero, rectPx: SIMD4(10, 20, 60, 30),
            effRect: MotionRect(left: 10, top: 20, right: 70, bottom: 50), directTurn: nil,
            localOpacity: opacity, activeClip: SIMD4(0, 0, 50, 40), activeFade: SIMD4(1, 2, 3, 4),
            pressTint: (nil, 0), shapeSnapShift: shift)
        var instances: [RenderInstance] = []
        var marks: [UInt32] = []
        runtime.emitShape(shape, context: context, instances: &instances, marks: &marks)
        #expect(marks == Array(repeating: 0, count: instances.count))
        return instances
    }

    @Test func zeroCoverageReservesSlotsOnlyWhenRequested() {
        let gradient = ShapeGradient.linear(Vec2(0, 0), Vec2(1, 0), [(0, .white), (1, .black)])
        let a = Vec2(1, 2), b = Vec2(20, 8)
        var shape = Shape().hidden()
            .rect([2, 2, 3, 4], color: .transparent)
            .rect([2, 2, 3, 0], color: .white)
            .rectGradient([2, 2, 3, 0], gradient: gradient)
            .segment(a, b, width: 1, cap: .round, color: .transparent)
        shape.appendOp(.segment(a: a, b: b, width: .nan, cap: .butt, color: .white))
        shape.appendOp(.stroke(points: [], closed: false, width: 2, cap: .round, color: .white))
        let final = shape.rect([1, 2, 3, 4], color: .white)
        let dynamic = emit(final)
        let fixed = emit(final.withFixedArity())
        #expect(dynamic.count == 2)
        #expect(fixed.count == final.ops.count)
        #expect(fixed.last == dynamic.last)
        let placeholder = RenderInstance(rect: SIMD4(10, 20, 0, 0), radii: .zero, fill: .zero, border: .zero,
                                         params: SIMD4(0, KIND_RECT, 0, 1), uv: .zero, clip: .zero, fade: .zero)
        #expect(dynamic.first == placeholder)
        #expect(fixed.dropLast().allSatisfy { $0 == placeholder })
        #expect(emit(final.withFixedArity(), opacity: 0) == Array(repeating: placeholder, count: final.ops.count))
    }

    @Test func inlineSegmentsMatchEquivalentStrokes() {
        let a = Vec2(5.177, 10), b = Vec2(30, 16.42)
        for cap: LineCap in [.round, .butt, .square] {
            for ink in [Color.white, Color.white.alpha(0.25)] {
                let single = emit(Shape().segment(a, b, width: 2.1, cap: cap, color: ink))
                let expanded = emit(Shape().strokeWith([a, b], closed: false, width: 2.1, cap: cap, color: ink))
                #expect(!single.isEmpty)
                #expect(single == expanded)
                if cap == .square { #expect(single.allSatisfy { $0.params.y == KIND_TRIANGLE }) }
                else { #expect(single.count == 1 && single.first?.params.y == KIND_SEGMENT) }
            }
        }
    }

    @Test func snappedRectsShareCanvasShift() {
        let shape = Shape().rect([1, 2, 3, 4], color: .white)
        let rest = emit(shape).first?.rect
        let translated = emit(shape, shift: SIMD2(1.25, -0.75)).first?.rect
        #expect(rest == SIMD4(11, 22, 3, 4))
        #expect(translated == SIMD4(12.25, 21.25, 3, 4))
    }
}
