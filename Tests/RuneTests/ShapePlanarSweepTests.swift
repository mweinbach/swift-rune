import Testing
@testable import Rune

@Suite("Compound path winding and intersections")
struct ShapePlanarSweepTests {
    private typealias P = ShapePlanar.Point2D
    private func square(_ x: Double, _ y: Double, _ size: Double) -> [P] {
        [P(x, y), P(x + size, y), P(x + size, y + size), P(x, y + size)]
    }

    private func loops(_ contours: [[P]], _ rule: FillRule = .nonZero) -> ShapePlanar.Loops {
        ShapePlanar.extractBoundaryLoops(contours, rule: rule, eps: ShapePlanar.scaleEps(contours))
    }

    @Test func sharedVertexAtACrossingUsesTheSameWedgesAsRust() {
        // The first vertex lies on a horizontal segment. Three contours
        // share this Y coordinate and two also share their top-left tip.
        let path = [
            [P(1, 10), P(-2, 0), P(10, -1)],
            [P(-9, 10), P(8, 10), P(0, 9)],
            [P(-9, 10), P(9, 9), P(-4, -1)],
        ]
        let nonzero = loops(path)
        #expect(nonzero.vertices.count == 15 && nonzero.holes.isEmpty)
        #expect(nonzero.outers.map(\.count).sorted() == [4, 13])
        let evenOdd = loops(path, .evenOdd)
        #expect(evenOdd.vertices == nonzero.vertices && evenOdd.holes.isEmpty)
        #expect(evenOdd.outers.map(\.count).sorted() == [3, 4, 4, 4, 4, 5])
    }

    @Test func repeatedAndCollinearSplitsKeepTheirNetWinding() {
        let a = square(0, 0, 10), b = square(5, 0, 10)
        for (rule, area) in [(FillRule.nonZero, 150.0), (.evenOdd, 100.0)] {
            let l = loops([a, b], rule)
            #expect(l.holes.isEmpty)
            #expect(l.outers.map { ShapePlanar.loopArea2(l.vertices, $0) }.reduce(0, +) == 2 * area)
        }
        #expect(loops([a, a], .evenOdd).outers.isEmpty)
        #expect(loops([a, a.reversed()]).outers.isEmpty)
        let nested = loops([a, square(2, 2, 6).reversed()])
        #expect(nested.outers.count == 1 && nested.holes.count == 1)
        #expect(nested.holes.first.map { ShapePlanar.loopArea2(nested.vertices, $0) } == -72)
    }

    @Test func disjointBandsRetireEarlierEdges() {
        let squares = (0..<1_024).map { i in square(Double(5 * i), Double(5 * i), 3) }
        let l = loops(squares)
        #expect(l.vertices.count == 4096 && l.holes.isEmpty)
        #expect(l.outers.count == 1024 && l.outers.allSatisfy { $0.count == 4 })
    }
}
