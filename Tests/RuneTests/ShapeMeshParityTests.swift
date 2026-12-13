import Testing
@testable import Rune

@Suite
struct ShapeMeshParityTests {
    @Test
    func triangleMeshesTruncateToCompleteFacesAndFadeAsOneSurface() {
        let triangle = [Vec2(0, 0), Vec2(10, 0), Vec2(10, 10)]
        let empty = Shape().triangles([Vec2](), colors: [.white])
            .triangles(Array(triangle.prefix(2)), colors: [.white])
            .triangles(triangle, colors: [])
        #expect(empty.isEmpty)
        let one = Shape().triangles(triangle + [Vec2(2, 3), Vec2(4, 5)], colors: [.white, .black])
        #expect(!one.isEmpty && !one.overlaps)
        #expect(one.ops == [.tris(points: triangle, colors: [.white])])
        let more = one.line(Vec2(0, 0), Vec2(10, 0), width: 1, cap: .butt, color: .black)
        #expect(more.overlaps)
        let points = triangle + [Vec2(0, 0), Vec2(10, 10), Vec2(0, 10)]
        let mesh = Shape().triangles(points, colors: [.white])
        #expect(!mesh.overlaps)
        #expect(mesh.drawn(0.5).ops == [.tris(points: points, colors: [.white.alpha(0.5)])])
        #expect(mesh.drawn(0).isEmpty)
    }

    @Test
    func crispCoverageSurvivesTrimmingRotationAndSvgConversion() {
        let triangle = [Vec2(0, 0), Vec2(10, 0), Vec2(10, 10)]
        let svg = "M0 0 H20 V20 H0 Z M5 5 H15 V15 H5 Z"
        let ring = Path.fromSvg(svg)
        let area = Area(ring, rule: .evenOdd)
        let empty = Shape().fillCrisp(Array(triangle.prefix(2)), color: .black)
            .fillPathCrisp(Path(), color: .black).fillSvgCrisp("", color: .black)
        #expect(empty.isEmpty)
        let combined = Shape().fillCrisp(triangle, color: .black)
            .fillPathCrispWith(ring, rule: .evenOdd, color: .black)
            .fillAreaCrisp(area, color: .black)
        let svgRing = Shape().fillSvgCrispWith(svg, rule: .evenOdd, color: .black)
        #expect(svgRing.ops == Array(combined.ops.dropFirst().prefix(1)))
        for shape in [combined, combined.drawn(0.5), combined.trimmed(start: 0, end: 0.5),
                      combined.rotated(0.4, pivot: Vec2(10, 10))] {
            #expect(shape.ops.count == 3)
            for op in shape.ops {
                guard case let .fillArea(source, _) = op else {
                    Issue.record("Crisp geometry lost its prepared edge masks")
                    continue
                }
                #expect(!source.antiAliased)
                let mask = source.triangles().triangles
                #expect(!mask.isEmpty)
                #expect(mask.allSatisfy { $0.aaMask == 0 })
            }
        }
        #expect(area.antiAliased)
        #expect(area.triangles().triangles.contains { $0.aaMask != 0 })
    }

    @Test
    func reusableCapacityAndViewBoxReset() {
        var shape = Shape.withCapacity(64)
        #expect(shape.isEmpty && shape.ops.capacity >= 64)
        shape = shape.viewBox(100, 50).rect([0, 0, 10, 20], color: .white)
        #expect(shape.ops.count == 1 && shape.viewBox == Vec2(100, 50))
        let capacity = shape.ops.capacity
        shape.clear()
        #expect(shape.isEmpty)
        #expect(shape.viewBox == nil)
        #expect(shape.ops.capacity == capacity)
    }
}
