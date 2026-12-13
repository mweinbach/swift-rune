// crates/rune/src/runtime/rect/tests.rs
import Testing
@testable import Rune

@Suite("Edge geometry used by damage and clips")
struct RuntimeRectTests {
    @Test func intersectLeavesDisjointEdgesInverted() {
        let a: SIMD4<Float> = [10, 20, 30, 40], b: SIMD4<Float> = [-5, 25, 20, 60]
        #expect(RuntimeRect.union(a, b) == [-5, 20, 30, 60])
        #expect(RuntimeRect.union(b, a) == PaintKeep.unionBounds(a, b))
        #expect(RuntimeRect.intersect(a, b) == [10, 25, 20, 40])
        let apart: SIMD4<Float> = [50, 50, 60, 60]
        #expect(RuntimeRect.intersect(a, apart) == [50, 50, 30, 40])
        #expect(PaintKeep.intersectBounds(a, apart) == intersectClipRects(apart, a))
        #expect(RuntimeRect.intersect(a, [.nan, .nan, .nan, .nan]) == a)
    }

    @Test func zeroTiesPreserveReferenceClipBits() {
        let a: SIMD4<Float> = [-0.0, 0, 0, -0.0]
        let b: SIMD4<Float> = [0, -0.0, -0.0, 0]
        for result in [RuntimeRect.union(a, b), RuntimeRect.intersect(a, b)] {
            for i in 0..<4 {
                #expect(result[i].bitPattern == b[i].bitPattern)
            }
        }
    }

    @Test func includingXYWHAndInsettingRetainsFractionalEdges() {
        #expect(RuntimeRect.union(.zero, xywh: [10, 20, 30, 40]) == [0, 0, 40, 60])
        #expect(RuntimeRect.union([5, 5, 5, 5], xywh: [0, 0, 10, 10]) == [0, 0, 10, 10])
        let edge: SIMD4<Float> = [0, 0, 10, 20]
        #expect(RuntimeRect.inset(edge, by: [1, 2, 3, 4]) == [1, 2, 7, 16])
        #expect(RuntimeRect.inset(edge, by: .zero) == edge)
        #expect(RuntimeRect.inset(edge, by: [-1, -0.5, -1, -1.5]) == [-1, -0.5, 11, 21.5])
    }

    @Test func pixelUnionDoesNotConvertViaFloat() {
        let first: SIMD4<UInt32> = [1, 2, 3, 4]
        #expect(RuntimeRect.union(first, [0, 3, 2, 9]) == [0, 2, 3, 9])
        let high: SIMD4<UInt32> = [1, 2, .max - 1, .max]
        #expect(RuntimeRect.union(first, high) == high)
        var patch = ImageAtlasPatch(fromRevision: 8, edges: [10, 20, 30, 40])
        patch.include([17, 8, 200, 30])
        #expect(patch.edges == [10, 8, 200, 40])
        #expect(patch.fromRevision == 8)
    }
}
