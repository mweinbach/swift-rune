import Testing
@testable import Rune

@MainActor
@Suite("Opaque dashed stroke painting")
struct OpaqueDashedStrokeTests {
    private func draw(_ shape: Shape, opacity: Float = 1, fade: SIMD4<UInt32> = .zero,
                      origin: Float = 0) -> ([RenderInstance], ShapeEmitFlags, Int) {
        let runtime = Runtime(state: (), viewport: Vec2(120, 80), pixelScale: 1) { _, _ in el() }
        let context = ShapePaintContext(
            drawFrac: 1, shapeTrim: nil, scale: 1, sc: Vec2(1, 1), nonScalingStrokes: false,
            shapeStill: true, canSnap: true, exactEdgesPx: SIMD4(origin, 0, origin + 100, 60),
            rigidPx: .zero, rectPx: SIMD4(origin, 0, 100, 60),
            effRect: MotionRect(left: origin, top: 0, right: origin + 100, bottom: 60),
            directTurn: nil, localOpacity: opacity, activeClip: NO_CLIP, activeFade: fade,
            pressTint: (nil, 0), shapeSnapShift: .zero)
        var instances: [RenderInstance] = [], marks: [UInt32] = []
        let flags = runtime.emitShape(shape, context: context, instances: &instances, marks: &marks)
        #expect(marks == Array(repeating: 0, count: instances.count))
        return (instances, flags, runtime.strokeMeshCache.count)
    }

    @Test func straightDashesMatchExplicitSegmentsAndShiftWithoutAnExpansion() {
        for cap in [LineCap.round, .butt] {
            let style = StrokeStyle(cap: cap, dashArray: [8, 4])
            let path = Shape().strokeStyled([Vec2(1, 6), Vec2(33, 6)], width: 2, style: style, color: .white)
            var explicit = Shape()
            for x: Float in [1, 13, 25] {
                explicit = explicit.segment(Vec2(x, 6), Vec2(x + 8, 6), width: 2, cap: cap, color: .white)
            }
            let (items, flags, cached) = draw(path)
            #expect(items == draw(explicit).0)
            #expect(items.count == 3)
            #expect(!flags.unshiftable && !flags.unquantizedTri && cached == 0)
            #expect(draw(path, origin: 7).0 == draw(explicit, origin: 7).0)
        }
    }

    @Test func dotsOffsetsZeroGapsAndCorners() {
        let points = [Vec2(1, 6), Vec2(31, 6)]
        let dots = Shape().strokeStyled(points, width: 2, style: StrokeStyle(dashArray: [0, 10]), color: .white)
        let items = draw(dots).0
        #expect(items.count == 4)
        #expect(items.allSatisfy { $0.params.y == KIND_SEGMENT && $0.radii.x == $0.radii.z })
        let style = StrokeStyle(cap: .butt, dashArray: [4, 0, 4, 4], dashOffset: 2)
        let joined = draw(Shape().strokeStyled(points, width: 2, style: style, color: .white)).0
        #expect(joined.first?.radii == SIMD4(1, 6, 7, 6))
        let path = [Vec2(1, 6), Vec2(16, 6), Vec2(16, 26)]
        let corner = Shape().strokeStyled(path, width: 2, style: StrokeStyle(dashArray: [10, 4]), color: .white)
        let (mixed, flags, cache) = draw(corner)
        #expect(mixed.contains { $0.params.y == KIND_SEGMENT })
        #expect(mixed.contains { $0.params.y == KIND_TRIANGLE })
        #expect(flags.unshiftable && flags.unquantizedTri && cache == 0)
    }

    @Test func overlapSensitiveAndTranslucentPathsKeepTheWindingMesh() {
        func line(_ cap: LineCap = .round, _ gap: Float = 5, width: Float = 3) -> Shape {
            Shape().strokeStyled([Vec2(1, 8), Vec2(47, 8)], width: width,
                                 style: StrokeStyle(cap: cap, dashArray: [6, gap]), color: .white)
        }
        for output in [draw(line(), opacity: 0.9999), draw(line(), fade: [1, 0, 0, 0]),
                       draw(line(.square)), draw(line(.round, 2)),
                       draw(line(.butt, 0.5, width: 0.4)), draw(line(.round, 1.5, width: 0.4))] {
            #expect(!output.0.isEmpty)
            #expect(output.0.allSatisfy { $0.params.y == KIND_TRIANGLE })
        }
    }
}
