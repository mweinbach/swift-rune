import Testing
import RuneMotion
@testable import Rune

@Suite("Vector scene traversal and shape sink")
struct VectorSceneTests {
    private struct Trace: VectorSink {
        var ops: [String] = []
        mutating func beginScene(_ box: Vec2) { ops.append("scene") }
        mutating func beginGroup(_ m: Affine2, _ opacity: Float) { ops.append("group") }
        mutating func endGroup() { ops.append("/group") }
        mutating func endScene() { ops.append("/scene") }
        mutating func fillPath(_ path: Path, _ rule: FillRule, _ aa: Bool, _ paint: ResolvedPaint,
                               _ m: Affine2, _ opacity: Float) { ops.append("path") }
        mutating func fillArea(_ area: Area, _ aa: Bool, _ paint: ResolvedPaint,
                               _ m: Affine2, _ opacity: Float) { ops.append("area") }
        mutating func fillRect(_ r: SIMD4<Float>, _ corners: SIMD4<Float>, _ aa: Bool, _ paint: ResolvedPaint,
                               _ m: Affine2, _ opacity: Float) { ops.append("rect") }
        mutating func strokePath(_ path: Path, _ width: Float, _ cap: LineCap, _ color: Color,
                                 _ scale: Bool, _ m: Affine2, _ opacity: Float) { ops.append("stroke") }
    }

    @Test func hierarchyOrderAndFastPaths() throws {
        let root = VectorGroup().name("root").opacity(0.5)
            .transform(VectorTransform2D().translated(Vec2(10, 20)).scaled(2))
            .shape(.roundedRect([0, 0, 20, 10], 4).fillGradient(.vertical(.white, .black))
                .stroke(VectorStroke(.white, 2).nonScaling()).strokeFirst().opacity(0.5))
        let scene = VectorScene(100, 100).group(root)
            .shape(.rect([0, 0, 10, 10]).transform(VectorTransform2D().rotated(.pi / 4)).fillColor(.white))
        #expect(scene.nodeCount == 3 && scene.isStatic)
        var out = Shape.withCapacity(16)
        let capacity = out.ops.capacity
        scene.sampleInto(0, &out)
        #expect(out.viewBox == Vec2(100, 100) && out.ops.capacity >= capacity)
        try #require(out.ops.count == 3)
        guard case let .stroke(_, _, width, _, color) = out.ops[0],
              case let .rectGradient(rect, radii, grad) = out.ops[1], case .fill = out.ops[2]
        else { Issue.record("Expected a stroke, gradient rectangle, then rotated fill"); return }
        #expect(width == 2 && color.a == 0.25)
        #expect(rect == [10, 20, 40, 20] && radii == [8, 8, 8, 8])
        #expect(grad.stops.first?.color.a == 0.25)
        let fit = scene.sampleShapeIn(Vec2(400, 200), 0, fit: .contain)
        #expect(fit.viewBox == nil)
        guard case .rectGradient(let bounds, _, _) = fit.ops[1] else { Issue.record("Missing fitted rect"); return }
        #expect(bounds == [120, 40, 80, 40])
        #expect(scene.sampleShapeIn(Vec2(0, 200), 0, fit: .contain).isEmpty)
        var trace = Trace()
        scene.evaluate(0, sink: &trace)
        #expect(trace.ops == ["scene", "group", "stroke", "rect", "/group", "rect", "/scene"])
    }

    @Test func depthVisibilityTimeRangesAndEndHold() {
        let shape = VectorShape.rect([0, 0, 10, 10]).fillColor(.white)
        var deep = VectorGroup().shape(shape)
        for _ in 0...VectorScene.maxGroupDepth { deep = VectorGroup().group(deep) }
        let nested = VectorScene(10, 10).group(deep).shape(shape.visible(false))
        #expect(nested.sampleShape(0).isEmpty)
        #expect(nested.nodeCount == VectorScene.maxGroupDepth + 2)
        let scene = VectorScene(10, 10).indefinite().group(VectorGroup().timeRange(1, 2).shape(shape))
        #expect(scene.activityAt(0) == .holdUntil(1))
        #expect(scene.activityAt(1.5) == .holdUntil(2))
        #expect(scene.activityAt(1.5, forward: false) == .holdUntil(1))
        #expect(scene.sampleShape(0).isEmpty && !scene.sampleShape(1).isEmpty)
        #expect(scene.sampleShape(2).isEmpty && !scene.sampleProgress(1).isEmpty)
        #expect(!scene.sampleShape(3).isEmpty)
    }

    @Test func stackedClipsAndScaledDashedStroke() throws {
        let clip = Path().polygon([[0, 0], [0, 40], [40, 40], [40, 0], [0, 0]])
        let matte = Path().polygon([[10, 0], [30, 0], [30, 30], [10, 30]])
        let line = Path().moveTo(-50, 20).lineTo(100, 20)
        let group = VectorGroup().transform(VectorTransform2D().scaled(2))
            .clip(VectorClip(clip)).matte(VectorMatte(.alpha, matte))
            .shape(.rect([-5, -5, 60, 60]).fillColor(.white))
            .shape(.path(line).stroke(VectorStroke(.black, 2).cap(.square).dashArray([2, 3]).dashOffset(1)))
        let frame = VectorScene(100, 100).group(group).shape(.rect([0, 0, 2, 2]).fillColor(.black)).sampleShape(0)
        try #require(frame.ops.count == 3)
        guard case .fill(let vertices, _) = frame.ops[0],
              case let .strokeStyled(pts, closed, width, style, _) = frame.ops[1], case .rect = frame.ops[2]
        else { Issue.record("Expected clipped geometry and unclipped sibling"); return }
        #expect(vertices.allSatisfy { $0.x >= 19.999 && $0.x <= 60.001 && $0.y >= -0.001 && $0.y <= 60.001 })
        #expect(pts == [Vec2(20, 40), Vec2(60, 40)])
        #expect(!closed && width == 4 && style.cap == .square && style.dashArray == [4, 6] && style.dashOffset == 2)
    }
}
