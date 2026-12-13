import Testing
import Rune
@testable import RuneMermaid

@Suite("Mermaid geometry")
struct MermaidGeometryTests {
    @Test func degeneratePolygonsHaveNoInterior() {
        #expect(!CanvasMath.containsPolygon([], .zero))
        #expect(!CanvasMath.containsPolygon([.zero], .zero))
    }

    @Test func evenOddMembershipIncludesTheArmsButExcludesTheNotch() {
        let square = [Vec2(0, 0), Vec2(10, 0), Vec2(10, 10), Vec2(0, 10)]
        #expect(CanvasMath.containsPolygon(square, Vec2(5, 5)))
        #expect(!CanvasMath.containsPolygon(square, Vec2(-1, 5)))
        #expect(!CanvasMath.containsPolygon(square, Vec2(15, 5)))
        let ell = [Vec2(0, 0), Vec2(6, 0), Vec2(6, 2), Vec2(2, 2), Vec2(2, 6), Vec2(0, 6)]
        #expect(CanvasMath.containsPolygon(ell, Vec2(1, 1)))
        #expect(CanvasMath.containsPolygon(ell, Vec2(1, 5)))
        #expect(CanvasMath.containsPolygon(ell, Vec2(5, 1)))
        #expect(!CanvasMath.containsPolygon(ell, Vec2(4, 4)))
    }

    @Test func cubicPassesThroughEndpointsAndSymmetricMidpoint() {
        let a = Vec2(0, 0), c1 = Vec2(0, 4), c2 = Vec2(10, 6), b = Vec2(10, 10)
        #expect(CanvasMath.bezier(a, c1, c2, b, 0) == a)
        #expect(CanvasMath.bezier(a, c1, c2, b, 1) == b)
        #expect(CanvasMath.bezier(a, c1, c2, b, 0.5) == Vec2(5, 5))
    }
}
