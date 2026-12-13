import Foundation
import RuneMotion
import Testing
@testable import Rune

@Suite("Single-coverage stroke expansion across local and global folds")
struct StrokeHybridTests {
    private let miter = StrokeStyle(cap: .butt, join: .miter)
    private let tau = Float(Double.pi * 2)

    private func loop(_ radius: Float, offset: Vec2 = Vec2(0, 0)) -> [Vec2] {
        var points: [Vec2] = []
        for i in 0..<1024 {
            let angle = tau * Float(i) / 1024
            points.append(Vec2(326 + radius * cos(angle), 344 + radius * sin(angle)))
        }
        points[0] = Vec2(points[0].x + offset.x, points[0].y + offset.y)
        return points
    }

    private func expand(_ line: [Vec2], closed: Bool, width: Float, style: StrokeStyle)
        -> (ExpandedTriangles, StrokeExpansionMode) {
        var mesh: ExpandedTriangles = ([], [])
        let mode = expandStrokeWithMode(line, closed: closed, width: width, style: style,
                                        vertices: &mesh.vertices, triangles: &mesh.triangles)
        #expect(!mesh.triangles.isEmpty)
        #expect(mesh.vertices.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        let allPositive = mesh.triangles.allSatisfy { triangle in
            let i = triangle.indices, v = mesh.vertices
            return StrokeExpansion.area(v[i[0]], v[i[1]], v[i[2]]) > 0
        }
        #expect(allPositive)
        return (mesh, mode)
    }

    private func hits(_ mesh: ExpandedTriangles, _ p: Vec2) -> Int {
        var count = 0
        triangle: for (indices, _) in mesh.triangles {
            for i in 0..<3 {
                let a = mesh.vertices[indices[i]], b = mesh.vertices[indices[(i + 1) % 3]]
                let cross = StrokeExpansion.area(a, b, p)
                if cross < 0 || (cross == 0 && !(a.y < b.y || (a.y == b.y && a.x > b.x))) {
                    continue triangle
                }
            }
            count += 1
        }
        return count
    }

    /// Test each covered sample against the triangles whose extents can
    /// touch it, including exact edges and vertices on shared diagonals.
    private func checkNeighborhood(_ mesh: ExpandedTriangles, center: Vec2, radius: Int, step: Float) {
        var covered = 0
        for y in -radius...radius {
            let py = center.y + Float(y) * step
            let row = mesh.triangles.filter { triangle in
                let i = triangle.indices
                let a = mesh.vertices[i[0]], b = mesh.vertices[i[1]], c = mesh.vertices[i[2]]
                return py >= min(a.y, b.y, c.y) && py <= max(a.y, b.y, c.y)
            }
            for x in -radius...radius {
                let p = Vec2(center.x + Float(x) * step, py)
                let n = hits((mesh.vertices, row), p)
                if n > 1 {
                    Issue.record("Stroke triangles overlap at \(p)")
                    return
                }
                covered += n
            }
        }
        #expect(covered > 0)
    }

    @Test func cleanAndDraggedClosedLoops() {
        let points = loop(260, offset: Vec2(12, 0))
        let (mesh, mode) = expand(points, closed: true, width: 2, style: miter)
        #expect(mode == .direct)
        #expect(mesh.triangles.count <= 2112)
        for i in [0, 1, 2, 256, 512, 768, 1023] { #expect(hits(mesh, points[i]) == 1) }
        #expect(hits(mesh, Vec2(326, 344)) == 0)
        for drag in [Vec2(20, 0), Vec2(40, 20), Vec2(0, 25), Vec2(-24, 8)] {
            let dragged = loop(200, offset: drag)
            let (repaired, route) = expand(dragged, closed: true, width: 2.66, style: miter)
            if case let .hybrid(direct, patch) = route {
                #expect(direct >= 950 && patch <= 74)
                #expect(StrokeBoundary.verifies(repaired.vertices, repaired.triangles))
            } else {
                Issue.record("Expected a local patch for \(drag), got \(route)")
            }
            checkNeighborhood(repaired, center: dragged[0], radius: 48, step: 0.5)
            for i in [64, 256, 512, 768] { #expect(hits(repaired, dragged[i]) == 1) }
            #expect(hits(repaired, Vec2(326, 344)) == 0)
        }
    }

    @Test func coincidentOpenCapsAndGlobalCrossing() {
        var open = loop(200)
        open.append(open[0])
        let (mesh, mode) = expand(open, closed: false, width: 2, style: miter)
        if case let .hybrid(direct, patch) = mode {
            #expect(direct >= 990 && patch <= 34)
        } else {
            Issue.record("Expected a local cap patch, got \(mode)")
        }
        #expect(hits(mesh, open[0]) <= 1)
        #expect(hits(mesh, Vec2(open[0].x - 0.25, open[0].y)) == 1)
        #expect(hits(mesh, open[512]) == 1)
        let crossed = loop(200, offset: Vec2(-480, 0))
        let (fold, route) = expand(crossed, closed: true, width: 2.66, style: miter)
        #expect(route == .planar)
        checkNeighborhood(fold, center: Vec2(126, 344), radius: 16, step: 0.5)
    }

    @Test func longGrazingEdgesAndSeparatedParallels() {
        typealias P = StrokeExpansion.Point
        let e = Double(sign: .plus, exponent: -26, significand: 1)
        #expect(StrokeBoundary.touches(P.zero, P(65536, 0), P(0, -e), P(65536, e)))
        #expect(!StrokeBoundary.touches(P.zero, P(65536, 0), P(0, 2), P(65536, 2)))
        #expect(!StrokeBoundary.touches(P.zero, P(65536, 65536), P(1, -1), P(65537, 65535)))
        let points = [Vec2(0, -0.25), Vec2(65536, -0.25), Vec2(65536, 4), Vec2(65520, 4),
                      Vec2(65520, Float(0.25).nextUp), Vec2(0, Float(0.25).nextDown)]
        let (mesh, mode) = expand(points, closed: false, width: 0.5, style: .init(cap: .butt, join: .bevel))
        #expect(mode == .planar)
        var count = 0
        for x: Float in [1000, 10000, 21840, 32768, 50000] {
            for y: Float in [-0.25, -0.05, 0, 0.05, 0.25] {
                let n = hits(mesh, Vec2(x, y))
                #expect(n <= 1)
                count += n
            }
        }
        #expect(count > 0)
    }

    @Test func spiralOverlapsRequirePlanarUnion() {
        var line: [Vec2] = []
        for i in 0..<256 {
            let t = tau * 4 * Float(i) / 255, radius = 6 + 3 * (t / tau)
            line.append(Vec2(100 + radius * cos(t), 100 + radius * sin(t)))
        }
        let (mesh, mode) = expand(line, closed: false, width: 5, style: .init(cap: .round, join: .round))
        #expect(mode == .planar)
        checkNeighborhood(mesh, center: Vec2(100, 100), radius: 22, step: 1)
    }
}
