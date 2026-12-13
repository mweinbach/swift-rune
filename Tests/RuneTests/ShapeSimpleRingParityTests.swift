import Foundation
import RuneMotion
import Testing
@testable import Rune

@Suite("Compact indexed triangulation")
struct ShapeSimpleRingParityTests {
    private func compare(_ points: [Vec2]) {
        let actual = Shape.triangulate(points)
        let reference = Shape.triangulateWide(points)
        #expect(actual.count == reference.count)
        #expect(zip(actual, reference).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 })
    }

    @Test func convexStarsAndThresholds() {
        for count in [3, 4, 5, 7, 18, 19, 20, 21, 60, 140, 200, 255, 256, 257, 300] {
            let circle: [Vec2] = (0..<count).map { i in
                let t = Double(i) * 2 * .pi / Double(count)
                return Vec2(Float(cos(t)) * 100, Float(sin(t)) * 100)
            }
            compare(circle)
            compare(circle.reversed())
            if count % 2 == 1 {
                compare((0..<count).map { circle[($0 * 2) % count] })
            }
            let wave: [Vec2] = (0..<count).map { i in Vec2(Float(i), sin(Float(i)) + 10) }
            compare(wave + [Vec2(Float(count), 0), Vec2(0, 0)])
        }
    }

    @Test func degenerateRingsAndRepeatedVertices() {
        compare([])
        compare([.zero, .zero])
        let corners = [Vec2(0, 0), Vec2(2, 0), Vec2(2, 2), Vec2(0, 2)]
        compare(corners + corners)
        compare(corners + [.zero, .zero, .zero])
        compare(corners + [Vec2(.nan, 0), Vec2(20, .infinity)])
        compare(corners.map { Vec2($0.x * 1e26, $0.y * 1e26) })
        compare((0..<80).map { Vec2(Float($0), 0) })
        compare((0..<101).map { Vec2(Float($0), $0 % 3 == 0 ? 1e-15 : 0) })
    }

    @Test func largeDashedOpenLineReusesBuffers() {
        let points: [Vec2] = (0...1_024).map { i in Vec2(Float(i) * 3, sin(Float(i) * 0.03) * 15) }
        let style = StrokeStyle(cap: .square, join: .bevel, dashArray: [20, 8])
        let mesh = expandStroke(points, width: 2, style: style)
        #expect(mesh.triangles.count >= 1_024 && mesh.triangles.count < 20_480)
        var vertices: [Vec2] = [], triangles: [ShapeTriangulate.Triangle] = []
        expandStrokeInto(points, width: 2, style: style, vertices: &vertices, triangles: &triangles)
        #expect(mesh.vertices == vertices)
        #expect(mesh.triangles.count == triangles.count)
        #expect(zip(mesh.triangles, triangles).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 })
    }
}
