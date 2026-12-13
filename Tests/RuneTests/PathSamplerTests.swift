import Foundation
import Testing
@testable import Rune

@Suite("Arc geometry and path-length sampling")
struct PathSamplerTests {
    @Test func clockwiseAndCounterclockwiseArc() throws {
        let path = Path.arc(center: [100, 100], radius: 50, startAngle: -.pi / 2, endAngle: 0)
        #expect(!path.isEmpty && abs(path.length - 25 * .pi) < 0.25)
        let start = try #require(path.sampleAt(0))
        #expect(abs(start.point.x - 100) < 1e-4 && abs(start.point.y - 50) < 1e-4)
        #expect(start.tangent.x > 0.99 && abs(start.angle) < 0.1)
        let mid = try #require(path.sampleAt(path.length * 0.5))
        #expect(abs(mid.point.x - 135.355) < 0.25 && abs(mid.point.y - 64.645) < 0.25)
        #expect(abs(mid.angle - .pi / 4) < 0.08)
        #expect(abs(hypot(mid.tangent.x, mid.tangent.y) - 1) < 1e-5)
        let end = try #require(path.sampleAt(path.length))
        #expect(abs(end.point.x - 150) < 1e-4 && abs(end.point.y - 100) < 1e-4)
        #expect(end.tangent.y > 0.99 && end.angle > .pi / 2 - 0.1)
        let bottom = Path.arc(Vec2.zero, 80, 3 * .pi / 4, .pi / 4)
        let other = try #require(bottom.sampleAt(bottom.length / 2))
        #expect(other.tangent.x > 0.99 && abs(other.angle) < 0.08)
    }

    @Test func invalidInputsAndHugeSweep() {
        for radius: Float in [0, -1, .infinity, .nan] {
            #expect(Path.arc(.zero, radius, 0, .pi).isEmpty)
        }
        #expect(Path.arc([.nan, 0], 10, 0, .pi).isEmpty)
        #expect(Path.arc([0, .infinity], 10, 0, .pi).isEmpty)
        #expect(Path.arc(.zero, 10, .nan, .pi).isEmpty)
        #expect(Path.arc(.zero, 10, 0, .infinity).isEmpty)
        #expect(Path.arc(.zero, 10, 1, 1).length == 0)
        let huge = Path.arc(.zero, 10, 0, 20_000 * .pi)
        #expect(huge.subpaths.first?.points.count == 4097)
        #expect(huge.length.isFinite)
    }

    @Test func closedPathAndDisconnectedContoursHaveNoPhantomEdges() throws {
        #expect(Path().bounds == nil)
        let dot = Path().moveTo(5, 5).lineTo(5, 5)
        #expect(dot.length == 0 && dot.sampleAt(0) == nil)
        let square = Path().polygon([[0, 0], [10, 0], [10, 10], [0, 10]])
        #expect(square.length == 40 && square.bounds == SIMD4(0, 0, 10, 10))
        #expect(square.sampleAt(10)?.tangent == Vec2(1, 0))
        let closing = try #require(square.sampleAt(35))
        #expect(closing.point == Vec2(0, 5) && abs(closing.angle + .pi / 2) < 1e-5)
        for value: Float in [-0.001, 40.001, .nan, .infinity, -.infinity] {
            #expect(square.sampleAt(value) == nil)
        }
        let path = Path().moveTo(0, 0).lineTo(10, 0).moveTo(100, 50).lineTo(100, 70)
        #expect(path.length == 30 && path.sampleAt(20)?.point == Vec2(100, 60))
        let table = path.transformedSampler(origin: .zero, scale: Vec2(1, 1))
        for n in -1...31 { #expect(table.sampleAt(Float(n)) == path.sampleAt(Float(n))) }
    }

    @Test func transformedSamplerPreservesDistanceAndTangentInPixelSpace() throws {
        let diagonal = Path().moveTo(0, 0).lineTo(10, 10)
        let table = diagonal.transformedSampler(origin: Vec2(5, 7), scale: Vec2(2, 1))
        #expect(abs(table.length - hypot(20, 10)) < 1e-4)
        let sample = try #require(table.sampleAt(table.length / 2))
        #expect(abs(sample.point.x - 15) < 1e-4 && abs(sample.point.y - 12) < 1e-4)
        #expect(abs(sample.angle - atan2(10, 20)) < 1e-5)
        #expect(diagonal.transformedSampler(origin: .zero, scale: .zero).length == 0)
        #expect(diagonal.transformedSampler(origin: Vec2(.nan, 0), scale: Vec2(1, 1)).length == 0)
    }

    @Test func svgAndExactBits() {
        let path = Path.fromSvg("M 0 0 L 30 40")
        #expect(path.length == 50 && path.sampleAt(25)?.point == Vec2(15, 20))
        #expect(path.sampleAt(25)?.tangent == Vec2(0.6, 0.8))
        let same = Path().moveTo(0, 0).lineTo(30, 40)
        #expect(path.eqBits(same) && path.hashBits() == same.hashBits())
        let changed = Path().moveTo(-0.0, 0).lineTo(30, 40)
        #expect(!path.eqBits(changed) && path.hashBits() != changed.hashBits())
        let bad = Path().moveTo(.nan, 0).lineTo(0, 4).lineTo(0, 8)
        #expect(bad.eqBits(bad) && bad.bounds == SIMD4(0, 4, 0, 4) && bad.length == 4)
    }
}
