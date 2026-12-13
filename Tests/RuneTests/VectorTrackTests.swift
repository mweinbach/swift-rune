import Testing
import RuneMotion
@testable import Rune

@Suite("Retained vector tracks and geometry")
struct VectorTrackTests {
    @Test func affineCompositionAndInverse() throws {
        let pivot = Vec2(10, 20)
        let motion = RuneMotion.Transform2D(tx: 12, ty: -7.5, sx: 2, sy: 0.5, rot: 0.75)
        let a = VectorTransform2D(motion).withPivot(pivot).toAffine()
        for (x, y) in zip(a.asArray, motion.toAffine(anchor: pivot)) { #expect(abs(x - y) < 1e-5) }
        let inverse = try #require(a.inverse())
        let point = inverse.transformPoint(a.transformPoint(Vec2(2, 1)))
        #expect(abs(point.x - 2) < 1e-5 && abs(point.y - 1) < 1e-5)
        let parent = Affine2.translate(100, 0).concat(.uniformScale(2))
        let child = Affine2.translate(5, 3)
        #expect(child.then(parent).transformPoint(Vec2(1, 2)) == Vec2(112, 10))
        #expect(parent.concat(child) == child.then(parent))
        #expect(Affine2.scale(0, 2).inverse() == nil)
        #expect(Affine2.skew(.nan, .infinity).isIdentity)
        let bad = VectorTransform2D(translate: Vec2(.nan, 4), scale: Vec2(.infinity, 2),
                                    rotate: .nan, skew: Vec2(-.infinity, 0), pivot: Vec2(.nan, 0))
        #expect(bad.toAffine().transformPoint(Vec2(3, 5)) == Vec2(3, 14))
    }

    @Test func duplicateKeysOutOfOrderAndSpringOvershoot() throws {
        let linear = Track<Float>.at(0, 10).linear(1, 30)
        #expect(linear.sample(-1) == 10 && linear.sample(.nan) == 10)
        #expect(linear.sample(0.5) == 20 && linear.sample(2) == 30)
        #expect(linear.keyCount == 2 && !linear.isConstant)
        #expect(Track<Float>.constant(5).eased(1, 15, .easeOut).sample(0.5) > 10)
        let reordered = Track<Float>.at(0, 0).linear(1, 100).hold(0.5, 40)
        #expect([0.25, 0.5, 0.75].map(reordered.sample) == [0, 40, 70])
        let spring = Track<Float>.at(0, 0).spring(0.8, 100, Spring(duration: 0.4, bounce: 0.45))
        #expect((1..<40).map { spring.sample(Double($0) * 0.02) }.max()! > 100)
        #expect(spring.sample(0.8) == 100)
        let keys: [TrackKey<Float>] = [.init(0, 0), .init(0.5, 10), .init(0.5, 90), .init(1, 100), .init(.nan, 999)]
        let cut = try #require(Track.tryFromKeys(keys))
        #expect(cut.keyCount == 4)
        #expect([0.25, 0.5, 0.75].map(cut.sample) == [5, 90, 95])
        #expect(Track<Float>.tryFromKeys([.init(.nan, 1)]) == nil)
        #expect(Track<Float>.at(1, 10).linear(0, 0).sample(0) == 0)
    }

    @Test func forwardAndBackwardPlateaus() {
        let t = Track<Float>.at(0.2, 0).linear(0.4, 1).linear(1.2, 1).hold(1.6, 2).linear(2, 2)
        #expect(t.activityAt(0) == .holdUntil(Double(Float(0.2))))
        #expect(t.activityAt(0.3) == .changing)
        #expect(t.activityAt(0.5) == .holdUntil(Double(Float(1.6))))
        #expect(t.activityAt(1.6) == .static)
        #expect(t.activityAt(2.5, forward: false) == .holdUntil(2))
        #expect(t.activityAt(1.8, forward: false) == .holdUntil(Double(Float(1.6))))
        #expect(t.activityAt(1.6, forward: false) == .changing)
        #expect(t.activityAt(1.4, forward: false) == .holdUntil(Double(Float(0.4))))
        #expect(t.activityAt(0.3, forward: false) == .changing)
        #expect(t.activityAt(0.1, forward: false) == .static)
        let plateau = Easing.piecewise([Vec2(0, 0), Vec2(0.25, 0.5), Vec2(0.75, 0.5), Vec2(1, 1)])
        #expect(Track<Float>.at(0, 0).eased(2, 10, plateau).activityAt(0.8) == .holdUntil(1.5))
    }

    @Test func premultipliedColorAndMixedGradientStops() {
        let half = Color.white.lerp(.transparent, 0.5)
        #expect(half.a == 0.5 && half.r > 0.99 && half.g > 0.99 && half.b > 0.99)
        let red = Color.p3(1, 0, 0)
        #expect(red.lerp(red, 0.5) == red)
        let g = ShapeGradient.linear([0, 0], [10, 0], [(0, .black), (1, .white)])
        let h = ShapeGradient.linear([0, 10], [20, 10], [(0, .white), (0.5, red), (1, .black)])
        let mid = g.lerp(h, 0.5)
        #expect(mid.stops.count == 3)
        #expect(mid.kind == .linear(start: Vec2(0, 5), end: Vec2(15, 5)))
        let matrix = Affine2.translate(10, 20).concat(.uniformScale(2))
        #expect(g.transformed(matrix).kind == .linear(start: Vec2(10, 20), end: Vec2(30, 20)))
        let radial = ShapeGradient.radial([5, 5], radius: 10, [(0, .white), (1, .black)])
        #expect(radial.transformed(matrix).kind == .radial(center: Vec2(20, 30), radius: Vec2(20, 20), rotation: 0))
        #expect(radial.transformed(.scale(0, 1)).isEmpty)
    }

    @Test func alignmentCollapsedContoursAndWrappedArcLengths() {
        let square = Path().polygon([[0, 0], [10, 0], [10, 10], [0, 10]])
        let shifted = Path().polygon([[10, 10], [0, 10], [0, 0], [10, 0]])
        #expect(morphPaths(square, shifted, 0.5) == square)
        let circle = circlePath(Vec2(5, 5), 5)
        let morph = MorphPath.between(square, circle, duration: 1)
        #expect(morph.sample(0) == square && morph.sample(1) == circle)
        #expect(morph.sample(0.5).subpaths[0].closed)
        #expect(morph.sample(0.5) == morphPaths(square, circle, 0.5))
        let two = square.polygon([[20, 20], [30, 20], [30, 30], [20, 30]])
        #expect(morphPaths(two, square, 0.5).subpaths[1].points[0] == Vec2(22.5, 22.5))
        let line = Path().moveTo(0, 0).lineTo(100, 0)
        #expect(trimPath(line, 0.8, 0.2).subpaths.isEmpty)
        #expect(trimPath(line, 0, 0.5, 0.75).subpaths.map(\.points) ==
                [[Vec2(75, 0), Vec2(100, 0)], [Vec2.zero, Vec2(25, 0)]])
        #expect(starPath(.zero, 10, 4, 5).subpaths[0].points.count == 10)
    }

    @Test func transformedAreaPreservesTriangulationAndEdgeMasks() {
        let ring = Path().polygon([[0, 0], [40, 0], [40, 40], [0, 40]])
            .polygon([[10, 10], [30, 10], [30, 30], [10, 30]])
        let area = Area(ring, rule: .evenOdd)
        #expect(area.transformed(.identity).shares(area))
        let moved = area.transformed(.translate(100, 50))
        #expect(moved.contains([105, 55]) && !moved.contains([120, 70]))
        let reflected = area.transformed(.scale(-1, 1))
        #expect(reflected.contains([-5, 5]) && !reflected.contains([-20, 20]))
        let a = area.triangles().triangles[0], b = reflected.triangles().triangles[0]
        #expect(b.indices == [a.indices[0], a.indices[2], a.indices[1]])
        let mask = a.aaMask
        #expect(b.aaMask == ((mask & 2) | ((mask & 1) << 2) | ((mask & 4) >> 2)))
        #expect(area.transformed(.scale(1, 0)).isEmpty)
        #expect(area.transformed(.translate(.nan, 0)).isEmpty)
    }
}
