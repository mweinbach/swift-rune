import Foundation
import Testing
@testable import Rune
@testable import RuneKit

@Suite("Continuous vector progress circles")
struct ContinuousProgressCircleTests {
    private let kit = Kit.neutral(dark: true)
    private let ink = Color(r: 0.4, g: 0.3, b: 0.1, a: 0.5)
    private typealias Circle = ProgressCircle<Int>

    @Test func thousandIndependentFractionsHaveDistinctEndpointsAndNoChildIcons() throws {
        var endPoints: Set<Vec2> = []
        for index in 1...1000 {
            let part = Float(index) / 1001
            let node = Circle(value: part).size(48).color(ink).build(kit)
            try #require(node.children.isEmpty && node.iconPayload == nil && node.shapes.count == 1)
            let ops = node.shapes[0].ops
            try #require(ops.count == 2)
            guard case let .stroke(points, closed, width, cap, color) = ops[1], let last = points.last else {
                Issue.record("Missing progress stroke at \(index)")
                return
            }
            #expect(!closed && cap == .round && width == 6)
            #expect(color == ink)
            let angle = Float(2 * Double.pi) * part - Float(Double.pi / 2)
            #expect(abs(last.x - (24 + 18 * cos(angle))) < 0.0001)
            #expect(abs(last.y - (24 + 18 * sin(angle))) < 0.0001)
            endPoints.insert(last)
        }
        #expect(endPoints.count == 1000)
        #expect(Circle.segmentCount(radius: 6) == 32)
        #expect(Circle.segmentCount(radius: 100) > 32)
        #expect(Circle.segmentCount(radius: .greatestFiniteMagnitude) == 128)
    }

    @Test func fixedAlphaClosedEndpointsAndBounds() throws {
        for part in [Float.nan, -.infinity, -1, 0, 1, .infinity] {
            let node = Circle(value: part).color(ink).build(kit)
            let ops = try #require(node.shapes.first?.ops)
            #expect(ops.count == (part >= 1 ? 2 : 1))
            for (index, op) in ops.enumerated() {
                guard case let .stroke(points, closed, width, cap, color) = op else {
                    Issue.record("Unexpected non-stroke shape")
                    return
                }
                #expect(closed && width == 2 && cap == .round)
                #expect(color == (index == 0 ? ink.alpha(ink.a * 0.2) : ink))
                #expect(points.count == 32)
                #expect(points.first != points.last)
                #expect(points.allSatisfy { $0.x >= 2 && $0.y >= 2 && $0.x <= 14 && $0.y <= 14 })
            }
        }
        let clear = Circle(value: 0.5).trackColor(.transparent).color(.transparent).build(kit)
        #expect(clear.shapes.first?.ops.isEmpty == true)
    }

    @Test func explicitWidthAndTrackScaleIndependently() throws {
        let scaled = kit.withTextScale(1.5)
        let circle = Circle(value: 0.321).thickness(3).color(.transparent).trackColor(ink)
        let node = circle.build(scaled)
        #expect(node.layout.height == .points(24))
        guard let ops = node.shapes.first?.ops, ops.count == 1,
              case let .stroke(points, _, width, _, color) = ops[0] else {
            Issue.record("Expected just a track")
            return
        }
        #expect(width == 3 && color == ink)
        let first = try #require(points.first)
        #expect(abs(first.y - 3) < 0.001)
        let oversized = circle.size(32).thickness(1000).build(kit)
        guard case let .stroke(_, _, maximum, _, _) = oversized.shapes[0].ops[0] else {
            Issue.record("Expected a clamped stroke")
            return
        }
        #expect(maximum == 14)
        for invalid in [Float.nan, .infinity, -1, 0] {
            let badSize = circle.size(invalid).build(kit)
            #expect(badSize.layout.width == .points(0))
            #expect(badSize.shapes.first?.ops.isEmpty == true)
            #expect(circle.thickness(invalid).build(kit).shapes.first?.ops.isEmpty == true)
        }
    }
}
