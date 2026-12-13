import Testing
import RuneMotion
import RuneRef
@testable import Rune

@Suite("Inline shape segments and visibility slots")
struct InlineShapeSegmentTests {
    @Test func builderAndResetRetainCapacity() {
        var shape = Shape.withCapacity(8)
        shape.appendOp(.hidden)
        shape.appendOp(.segment(a: Vec2(3, 1), b: Vec2(3, 7), width: 2, cap: .round, color: .white))
        shape = shape.withFixedArity()
        #expect(shape.fixedArity)
        #expect(shape != Shape().hidden().segment([3, 1], [3, 7], width: 2, cap: .round, color: .white))
        #expect(shape.pieceCount == 1 && !shape.overlaps)
        #expect(shape.style == .stroke(color: .white, width: 2, roundCap: true))
        #expect(shape.path == Shape().line([3, 1], [3, 7], width: 2, cap: .round, color: .white).path)
        let capacity = shape.ops.capacity
        shape.clear()
        #expect(!shape.fixedArity && shape.ops.isEmpty && shape.ops.capacity == capacity)
        for w: Float in [0, -1, .nan] {
            #expect(shape.segment(.zero, .zero, width: w, cap: .round, color: .white).isEmpty)
        }
    }

    @Test func rotationAndTrimPreserveInlineOperations() throws {
        let shape = Shape().withFixedArity().hidden()
            .line([0, 0], [10, 0], width: 1, cap: .butt, color: .black)
            .segment([10, 0], [20, 0], width: 2, cap: .round, color: .white)
        let sliced = shape.trimmed(start: 0.625, end: 0.875)
        #expect(sliced.fixedArity)
        #expect(sliced.ops == [.hidden, .segment(a: Vec2(12.5, 0), b: Vec2(17.5, 0),
                                                 width: 2, cap: .round, color: .white)])
        let rotated = shape.rotated(Float.pi / 2, pivot: .zero)
        #expect(rotated.fixedArity && rotated.ops.first == .hidden)
        guard case let .segment(a, b, width, cap, color) = rotated.ops.last else {
            Issue.record("Rotation must preserve an inline segment")
            return
        }
        #expect(abs(a.x) < 0.0001 && abs(a.y - 10) < 0.0001)
        #expect(abs(b.x) < 0.0001 && abs(b.y - 20) < 0.0001)
        #expect(width == 2 && cap == .round && color == .white)
    }

    @MainActor @Test func referenceMatchesLineForAllCaps() {
        func frame(_ shape: Shape) -> RefScene {
            let rt = Runtime(state: 0, viewport: Vec2(50, 50), pixelScale: 2) { _, _ in
                col().child(canvas(shape).size(50, 50).opacity(0.72))
            }
            return rt.frame(at: 0)
        }
        for cap: LineCap in [.round, .butt, .square] {
            let line = Shape().line([1, 4], [37, 25], width: 3, cap: cap, color: .white)
            let segment = Shape().withFixedArity().hidden()
                .segment([1, 4], [37, 25], width: 3, cap: cap, color: .white).hidden()
            let expected = frame(line)
            #expect(!expected.primitives.isEmpty)
            #expect(frame(segment).primitives == expected.primitives)
        }
    }
}
