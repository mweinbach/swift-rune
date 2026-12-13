import Foundation
import RuneMotion
import Testing
@testable import Rune

@Suite("Styled path expansion and single-coverage strokes")
struct StrokeExpansionParityTests {
    @Test func directRibbonScratchShrinksOnActiveTrimAndReleasesAtRest() {
        clearStrokeScratch()
        defer { clearStrokeScratch() }
        #expect(StrokeExpansionScratch.retainedBytes == 0)
        let points: [Vec2] = (0...2048).map { i in
            let t = Float(i)
            return Vec2(4 + t * 0.75, 24 + sin(t * 0.04) * 14)
        }
        let style = StrokeStyle(cap: .butt, join: .miter)
        let mesh = expandStroke(points, width: 4, style: style)
        #expect(!mesh.vertices.isEmpty && !mesh.triangles.isEmpty)
        let peak = StrokeExpansionScratch.retainedBytes
        #expect(peak > 0)
        trimStrokeScratch()
        #expect(StrokeExpansionScratch.retainedBytes < peak)
        clearStrokeScratch()
        #expect(StrokeExpansionScratch.retainedBytes == 0)
    }

    private func area(_ mesh: ExpandedTriangles) -> Double {
        mesh.triangles.reduce(0) { area, triangle in
            let i = triangle.indices
            let a = mesh.vertices[i[0]], b = mesh.vertices[i[1]], c = mesh.vertices[i[2]]
            return area + abs(Double(b.x - a.x) * Double(c.y - a.y) - Double(c.x - a.x) * Double(b.y - a.y)) * 0.5
        }
    }

    private func hits(_ mesh: ExpandedTriangles, _ x: Float, _ y: Float) -> Int {
        var count = 0
        for (indices, _) in mesh.triangles {
            var positive = false, negative = false, onTopLeft = true
            for i in 0..<3 {
                let a = mesh.vertices[indices[i]], b = mesh.vertices[indices[(i + 1) % 3]]
                let cross = (b.x - a.x) * (y - a.y) - (b.y - a.y) * (x - a.x)
                if cross > 0 { positive = true }
                if cross < 0 { negative = true }
                if cross == 0 && !(a.y < b.y || (a.y == b.y && a.x > b.x)) { onTopLeft = false }
            }
            if positive != negative && onTopLeft { count += 1 }
        }
        return count
    }

    @Test func squareCapsAndOuterEdgeMasks() {
        let vertices = [Vec2(12, 16), Vec2(32, 16)]
        let mesh = expandStroke(vertices, width: 4, style: .init(cap: .square))
        #expect(abs(area(mesh) - 96) < 0.001)
        #expect(mesh.triangles.count == 2)
        #expect(mesh.triangles.map(\.aaMask.nonzeroBitCount) == [2, 2])
        #expect(hits(mesh, 10.25, 16) == 1)
        #expect(hits(mesh, 33.75, 16) == 1)
        #expect(hits(mesh, 34.25, 16) == 0)
        let flat = expandStroke(vertices, width: 4, style: .init(cap: .butt))
        #expect(abs(area(flat) - 80) < 0.001)
        #expect(hits(flat, 10.25, 16) == 0)
        let zero = [Vec2(8, 8), Vec2(8, 8)]
        #expect(expandStroke(zero, width: 2, style: .init(cap: .butt)).triangles.isEmpty)
        #expect(abs(area(expandStroke(zero, width: 2, style: .init(cap: .square))) - 4) < 0.001)
    }

    @Test func joinsClampAtMiterLimit() {
        let corner = [Vec2(0, 0), Vec2(10, 0), Vec2(10, 10)]
        let style = StrokeStyle(cap: .butt, join: .miter)
        let miter = expandStroke(corner, width: 4, style: style)
        let bevel = expandStroke(corner, width: 4, style: style.withJoin(.bevel))
        let round = expandStroke(corner, width: 4, style: style.withJoin(.round))
        let limited = expandStroke(corner, width: 4, style: style.withMiterLimit(1.4))
        #expect(abs(area(miter) - 80) < 0.001)
        #expect(abs(area(bevel) - 78) < 0.001)
        #expect(area(bevel) < area(round))
        #expect(area(round) < area(miter))
        #expect(abs(area(limited) - area(bevel)) < 0.001)
        #expect(hits(miter, 11.8, -1.6) == 1)
        #expect(hits(round, 11.8, -1.6) == 0)
        #expect(hits(limited, 11.8, -1.6) == 0)
    }

    @Test func crossingAndClosedStrokesDoNotOverdraw() {
        let x = [Vec2(0, 0), Vec2(24, 24), Vec2(24, 0), Vec2(0, 24)]
        let mesh = expandStroke(x, width: 4, style: .init())
        #expect(hits(mesh, 12.25, 11.875) == 1)
        #expect(hits(mesh, 23.75, 21) == 1)
        #expect(hits(mesh, 3.125, 12.25) == 0)
        let box = [Vec2(0, 0), Vec2(10, 0), Vec2(10, 10), Vec2(0, 10)]
        let ring = expandStroke(box, closed: true, width: 4, style: .init(join: .miter))
        #expect(abs(area(ring) - 160) < 0.001)
        #expect(hits(ring, 4, 5) == 0)
        #expect(hits(ring, 1.125, 0.625) == 1)
        #expect(ring.triangles.allSatisfy { $0.aaMask.nonzeroBitCount == 1 })
    }

    @Test func dashNormalizationOffsetAndDots() {
        let style = StrokeStyle(cap: .butt)
        #expect(style.withDashArray([1, 3, 5]).dashArray == [1, 3, 5, 1, 3, 5])
        for invalid: [Float] in [[1, .nan], [2, -1], [0, 0], [3, 0], [1, .infinity], Array(repeating: 1, count: 33)] {
            #expect(!style.withDashArray(invalid).isDashed)
        }
        #expect(style.withDashOffset(.infinity).dashOffset == 0)
        #expect(style.withMiterLimit(.infinity).miterLimit == 4)
        let line = [Vec2(0, 0), Vec2(18, 0)]
        let dash = style.withDashArray([4, 2])
        let forward = expandStroke(line, width: 2, style: dash.withDashOffset(4))
        let backward = expandStroke(line, width: 2, style: dash.withDashOffset(-2))
        #expect(forward.vertices == backward.vertices)
        #expect(hits(forward, 1, 0) == 0)
        #expect(hits(forward, 4, 0) == 1)
        let dots = style.withDashArray([0, 8])
        #expect(expandStroke(line, width: 4, style: dots).triangles.isEmpty)
        for cap: LineCap in [.round, .square] {
            let mesh = expandStroke([Vec2(0, 0), Vec2(16, 0)], width: 4, style: dots.withCap(cap))
            #expect(hits(mesh, 0, 0) == 1)
            #expect(hits(mesh, 8, 0) == 1)
            #expect(hits(mesh, 16, 0) == 1)
            #expect(hits(mesh, 12, 0) == 0)
        }
    }

    @Test func seamMergingAndMicroscopicDashFallback() {
        let box = [Vec2(0, 0), Vec2(10, 0), Vec2(10, 10), Vec2(0, 10)]
        let style = StrokeStyle(cap: .butt, join: .miter, dashArray: [10, 10], dashOffset: 5)
        let mesh = expandStroke(box, closed: true, width: 4, style: style)
        #expect(hits(mesh, -1.5, -1.5) == 1)
        #expect(hits(mesh, 11.5, 11.5) == 1)
        #expect(hits(mesh, 10, 0) == 0)
        let line = [Vec2(0, 0), Vec2(100, 0)]
        let micro = expandStroke(line, width: 2, style: style.withDashArray([0.001, 0.001]))
        #expect(abs(area(micro) - 200) < 0.01)
        let empty = expandStroke(line, width: 2, style: style.withDashArray([0, 0.001]))
        #expect(empty.triangles.isEmpty)
    }

    @Test func hostileInputsFailClosedAndReusableBuffersAreCleared() {
        var vertices: [Vec2] = [.zero]
        var triangles: [ShapeTriangulate.Triangle] = [([0, 0, 0], 0)]
        for width: Float in [0, -1, .nan, .infinity, 100_000] {
            expandStrokeInto([Vec2(0, 0), Vec2(1, 1)], width: width, style: .init(),
                             vertices: &vertices, triangles: &triangles)
            #expect(vertices.isEmpty && triangles.isEmpty)
        }
        for x: Float in [.nan, .infinity, 1e6, -1e10] {
            let mesh = expandStroke([Vec2(0, 0), Vec2(x, 10)], width: 4, style: .init())
            #expect(mesh.vertices.isEmpty && mesh.triangles.isEmpty)
        }
    }

    @Test func buildersRotationCrispCoverageAndTrimPhase() {
        let style = StrokeStyle(cap: .square, join: .miter, dashArray: [6, 4], dashOffset: 1)
        let data = "M0 0 L20 0 L20 20"
        var shape = Shape.withCapacity(2).strokeSvgStyled(data, width: 2, style: style, color: .white)
        #expect(shape == Shape().strokePathStyled(.fromSvg(data), width: 2, style: style, color: .white))
        #expect(!shape.overlaps)
        #expect(shape.drawn(0).isEmpty)
        #expect(shape.drawn(1) == shape)
        let turned = shape.rotated(.pi / 2, pivot: .zero)
        guard case let .strokeStyled(points, _, _, rotated, _) = turned.ops.first,
              case let .strokeStyled(trimmed, closed, _, shifted, _) = shape.trimmed(start: 0.1, end: 0.9).ops.first else {
            Issue.record("missing transformed stroke")
            return
        }
        #expect(rotated == style)
        #expect(abs(points[1].y - 20) < 0.001)
        #expect(!closed && shifted.dashOffset == 5)
        #expect(trimmed.first == Vec2(4, 0))
        shape.clear()
        #expect(shape.isEmpty)
        let crisp = shape.fillSvgCrisp("M0 0 L20 0 L20 20Z", color: .white)
        guard case let .fillArea(area, _) = crisp.ops.first else {
            Issue.record("missing crisp fill")
            return
        }
        #expect(!area.antiAliased)
        #expect(!area.triangles().triangles.isEmpty)
        #expect(area.triangles().triangles.allSatisfy { $0.aaMask == 0 })
    }
}
