import Foundation
import Testing
@testable import Rune

/// Ports `crates/rune-core/src/shape/gradient_tests.rs` (`8fd139591`, `44329e8d1`).
@Suite("Sync3355 graphics: shape gradients (rune-core)")
struct Sync3355GraphicsShapeGradientTests {
    static let red = Color(r: 1, g: 0, b: 0, a: 1)
    static let green = Color(r: 0, g: 1, b: 0, a: 1)
    static let blue = Color(r: 0, g: 0, b: 1, a: 1)

    @Test("gradient_normalizes_stops_and_rejects_invalid_geometry")
    func gradientNormalizesStopsAndRejectsInvalidGeometry() {
        let (red, green, blue) = (Self.red, Self.green, Self.blue)
        // Unsorted and out-of-range stops normalize cleanly; non-finite stops are dropped.
        let g = ShapeGradient.linear(Vec2(0, 0), Vec2(100, 0), [(1.5, blue), (.nan, green), (-0.2, red), (0.5, green)])
        #expect(!g.isEmpty)
        #expect(g.stops.count == 3)
        #expect(g.stops[0] == GradientStop(red, at: 0))
        #expect(g.stops[1] == GradientStop(green, at: 0.5))
        #expect(g.stops[2] == GradientStop(blue, at: 1))

        // Single stop expands to [0, 1].
        let single = ShapeGradient.linearAngle(.pi, [(0.4, red)])
        #expect(single.stops == [GradientStop(red, at: 0), GradientStop(red, at: 1)])

        // Invalid geometry produces an empty gradient.
        #expect(ShapeGradient.linear(Vec2(.nan, 0), Vec2(10, 0), [(0, red), (1, blue)]).isEmpty)
        #expect(ShapeGradient.linearAngle(.infinity, [(0, red), (1, blue)]).isEmpty)
        #expect(ShapeGradient.radial(Vec2(10, 10), radius: 0, [(0, red), (1, blue)]).isEmpty)
        #expect(ShapeGradient.radial(Vec2(10, 10), radii: Vec2(-5, 10), [(0, red), (1, blue)]).isEmpty)
        #expect(ShapeGradient.linear(Vec2(0, 0), Vec2(10, 0), [(Float, Color)]()).isEmpty)

        // RadialRadius conversions accept a circle, [rx, ry], and (rx, ry).
        #expect(RadialRadius.circle(12).shapeRadii == Vec2(12, 12))
        #expect(RadialRadius([8, 16]).shapeRadii == Vec2(8, 16))
        #expect(RadialRadius(4, 9).shapeRadii == Vec2(4, 9))
        #expect(RadialRadius.farthestCorner.shapeRadii == nil)
        #expect(ShapeGradient.radial(Vec2(0, 0), radius: RadialRadius.xy(4, 9), [(0, red), (1, blue)]).kind
            == .radial(center: Vec2(0, 0), radius: Vec2(4, 9), rotation: 0))
    }

    @Test("gradient_sample_and_alpha_and_rotation")
    func gradientSampleAndAlphaAndRotation() {
        let (red, blue) = (Self.red, Self.blue)
        let g = ShapeGradient.linear(Vec2(0, 0), Vec2(100, 0), [(0, red), (1, blue)])
        #expect(g.sample(-0.5) == red)
        #expect(g.sample(0) == red)
        #expect(g.sample(1) == blue)
        #expect(g.sample(2) == blue)
        let mid = g.sample(0.5)
        #expect(abs(mid.r - 0.5) < 1e-5 && abs(mid.b - 0.5) < 1e-5 && abs(mid.a - 1) < 1e-5)

        // Premultiplied interpolation toward transparent keeps colour clean without dark bleed.
        let half = ShapeGradient.vertical(red, .transparent).sample(0.5)
        #expect(abs(half.r - 1) < 1e-5 && abs(half.a - 0.5) < 1e-5)

        let dimmed = g.withAlpha(0.5)
        #expect(abs(dimmed.stops[0].color.a - 0.5) < 1e-5)
        #expect(abs(dimmed.stops[1].color.a - 0.5) < 1e-5)

        // Clockwise 90 deg rotation about [0, 0] turns [100, 0] to [0, 100].
        guard case let .linear(start, end) = g.rotated(.pi / 2, pivot: Vec2(0, 0)).kind else {
            Issue.record("expected linear")
            return
        }
        #expect(abs(start.x) < 1e-4 && abs(start.y) < 1e-4)
        #expect(abs(end.x) < 1e-4 && abs(end.y - 100) < 1e-4)

        // Radial gradient rotates its center and records the ellipse rotation.
        let rg = ShapeGradient.radial(Vec2(20, 0), radii: Vec2(10, 4), [(0, red), (1, blue)]).rotated(.pi / 2, pivot: Vec2(0, 0))
        guard case let .radial(center, radius, rotation) = rg.kind else {
            Issue.record("expected radial")
            return
        }
        #expect(abs(center.x) < 1e-4 && abs(center.y - 20) < 1e-4)
        #expect(radius == Vec2(10, 4))
        #expect(abs(rotation - .pi / 2) < 1e-5)

        // An angled ramp just adds the turn.
        #expect(ShapeGradient.linearAngle(0, [(0, red), (1, blue)]).rotated(0.25, pivot: Vec2(3, 4)).kind == .linearAngle(angle: 0.25))
    }

    @Test("shape_gradient_builders_overlaps_and_trimmed")
    func shapeGradientBuildersOverlapsAndTrimmed() {
        let grad = ShapeGradient.vertical(Self.red, Self.blue)
        let ring = "M 0 0 H 40 V 40 H 0 Z M 10 10 H 30 V 30 H 10 Z"

        // A single gradient op does not overlap with itself (partitioned triangles are disjoint).
        let single = Shape().fillSvgGradientWith(ring, rule: .evenOdd, gradient: grad)
        #expect(!single.isEmpty)
        #expect(!single.overlaps)
        if case let .fillCompoundGradient(contours, rule, _)? = single.ops.first, single.ops.count == 1 {
            #expect(contours.count == 2)
            #expect(rule == .evenOdd)
        } else {
            Issue.record("expected one fillCompoundGradient, got \(single.ops)")
        }

        // An empty gradient adds nothing.
        let emptyGrad = ShapeGradient.linear(Vec2(0, 0), Vec2(10, 0), [(Float, Color)]())
        #expect(Shape().fillSvgGradient("M0 0 H10 V10 Z", gradient: emptyGrad).isEmpty)
        #expect(Shape().rectGradient([0, 0, 10, 10], gradient: emptyGrad).isEmpty)

        // Trimming fades gradient fills just like solid fills.
        let half = single.drawn(0.5)
        if case let .fillCompoundGradient(_, _, gradient)? = half.ops.first, half.ops.count == 1 {
            #expect(abs(gradient.stops[0].color.a - 0.5) < 1e-5)
            #expect(abs(gradient.stops[1].color.a - 0.5) < 1e-5)
        } else {
            Issue.record("expected fillCompoundGradient, got \(half.ops)")
        }

        // Multiple ops count as overlapping for opacity layer isolation.
        let combo = Shape()
            .rectGradient([0, 0, 20, 20], gradient: grad)
            .strokeSvg("M0 0 L20 20", width: 2, cap: .round, color: .white)
        #expect(combo.overlaps)
    }

    @Test("path_area_and_shape_rotated_preserve_geometry_and_containment")
    func pathAreaAndShapeRotatedPreserveGeometryAndContainment() {
        // Arm extending right from pivot [50, 50]: [50, 45]..[90, 55].
        let arm = Path.fromSvg("M 50 45 H 90 V 55 H 50 Z")
        let area = Area(arm, rule: .nonZero)
        #expect(area.contains(Vec2(75, 50)))
        #expect(!area.contains(Vec2(50, 75)))

        // Rotate 90 deg clockwise about [50, 50]: the arm now extends downward.
        let rotArea = area.rotated(.pi / 2, pivot: Vec2(50, 50))
        #expect(rotArea.contains(Vec2(50, 75)))
        #expect(!rotArea.contains(Vec2(75, 50)))
        let (_, tris) = area.triangles()
        let (_, rotTris) = rotArea.triangles()
        #expect(rotTris.map(\.indices) == tris.map(\.indices) && rotTris.map(\.aaMask) == tris.map(\.aaMask),
                "reuses cached triangulation")

        // Path.rotated matches Area.rotated.
        let rotPath = arm.rotated(.pi / 2, pivot: Vec2(50, 50))
        let areaFromRotPath = Area(rotPath, rule: .nonZero)
        #expect(areaFromRotPath.contains(Vec2(50, 75)))
        #expect(!areaFromRotPath.contains(Vec2(75, 50)))

        // Shape.rotated converts rect and rectGradient ops into rotated polygons.
        let sh = Shape()
            .rect([50, 45, 40, 10], color: Self.red)
            .roundedRectGradient([50, 45, 40, 10], radius: 2, gradient: .vertical(Self.red, Self.blue))
        let rotSh = sh.rotated(.pi / 2, pivot: Vec2(50, 50))
        if case .fill = rotSh.ops[0] {} else { Issue.record("expected fill, got \(rotSh.ops[0])") }
        if case .fillGradient = rotSh.ops[1] {} else { Issue.record("expected fillGradient, got \(rotSh.ops[1])") }
        // A no-op turn returns the shape unchanged.
        #expect(sh.rotated(0, pivot: Vec2(50, 50)) == sh)

        // Rounded rect flattening clamps oversized radii and produces a valid closed polygon.
        let pill = Shape.roundedRectPoints([0, 0, 20, 10], radii: [20, 20, 20, 20])
        #expect(pill.count >= 8)
        #expect(pill.allSatisfy { $0.x >= -1e-4 && $0.x <= 20 + 1e-4 && $0.y >= -1e-4 && $0.y <= 10 + 1e-4 })
    }

    @Test("svg_path_all_commands_and_malformed_resilience_with_gradient")
    func svgPathAllCommandsAndMalformedResilienceWithGradient() {
        // Every SVG 2 command (M/m, L/l, H/h, V/v, C/c, S/s, Q/q, T/t, A/a, Z/z) with a gradient fill.
        let d = "M 10 10 L 30 10 h 10 v 10 C 45 25 45 35 40 40 S 30 45 25 40 Q 20 35 15 40 T 10 30 A 5 5 0 0 1 10 20 a 5 5 0 0 0 0 -10 Z"
        let g = ShapeGradient.radial(Vec2(25, 25), radius: 25, [(0, Self.red), (1, Self.blue)])
        #expect(!Shape().fillSvgGradient(d, gradient: g).isEmpty)

        // A malformed trailing command preserves the valid prefix (Blink/Chromium semantics).
        #expect(!Shape().fillSvgGradient("M0 0 H20 V20 H0 Z ??? invalid", gradient: g).isEmpty)
    }
}
