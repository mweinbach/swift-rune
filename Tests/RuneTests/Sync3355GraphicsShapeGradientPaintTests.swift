import Foundation
import Testing
@testable import Rune

/// Ports `crates/rune/src/runtime/paint/shape/gradient_tests.rs` (`8fd139591`, `44329e8d1`):
/// gradient slicing through the production painter, the analytic rect fast path, layer-free
/// shape rotation, and SVG export.
@Suite("Sync3355 graphics: shape gradient paint + direct rotation")
struct Sync3355GraphicsShapeGradientPaintTests {
    static let red = Color(r: 1, g: 0, b: 0, a: 1)
    static let blue = Color(r: 0, g: 0, b: 1, a: 1)
    static let white = Color.white
    static let bg = Color(r: 0.05, g: 0.05, b: 0.05, a: 1)
    static let black = Color(r: 0, g: 0, b: 0, a: 1)

    private static func count(_ frame: RenderFrame, _ kind: Float) -> Int {
        frame.instances.filter { $0.params.y == kind }.count
    }

    /// CPU-rasterized BGRA bytes for `frame`.
    private static func cpuRender(_ frame: RenderFrame) throws -> [UInt8] {
        var target = CpuBootTarget(width: frame.width, height: frame.height)
        _ = try CpuBoot.paint(CpuBootScene(frame: frame), into: &target, threads: 1)
        return target.pixels
    }

    /// `[r, g, b, a]` at `(x, y)` of BGRA bytes `buf` that is `w` pixels wide.
    private static func rgba(_ buf: [UInt8], _ w: Int, _ x: Int, _ y: Int) -> [Int] {
        let o = (y * w + x) * 4
        return [Int(buf[o + 2]), Int(buf[o + 1]), Int(buf[o]), Int(buf[o + 3])]
    }

    @Test("linear_gradient_compound_svg_rasterizes_smoothly_without_seams_and_respects_even_odd_hole")
    func linearGradientCompoundSvg() throws {
        // 80x80 square with a 30x30 centre hole, filled with a 50%-alpha left-to-right red->blue gradient.
        let donut = "M 10 10 H 90 V 90 H 10 Z M 35 35 H 65 V 65 H 35 Z"
        let grad = ShapeGradient.linear(Vec2(10, 50), Vec2(90, 50), [(0, Self.red.alpha(0.5)), (1, Self.blue.alpha(0.5))])
        let shape = Shape().fillSvgGradientWith(donut, rule: .evenOdd, gradient: grad)
        let rt = Runtime(state: 0, viewport: Vec2(100, 100), pixelScale: 1) { _, _ in
            el().size(100, 100).bg(Self.bg).child(canvas(shape).size(100, 100))
        }
        rt.pageMode()
        let frame = rt.renderFrame(at: 0)
        #expect(Self.count(frame, KIND_LAYER) == 0, "gradient shape must emit zero KIND_LAYER markers")
        let triCount = Self.count(frame, KIND_TRIANGLE)
        #expect(triCount >= 16, "linear gradient should slice into multiple bands, got \(triCount)")

        let px = try Self.cpuRender(frame)
        let bgPx = Self.rgba(px, 100, 2, 2)
        // Centre hole stays exact background colour (EvenOdd fill rule preserved).
        for y in 40..<60 {
            for x in 40..<60 {
                #expect(Self.rgba(px, 100, x, y) == bgPx, "hole pixel (\(x),\(y)) must stay background")
            }
        }
        // Top solid band (y = 22): smoothly transitions red -> blue with no seams or double blending.
        let left = Self.rgba(px, 100, 14, 22)
        let mid = Self.rgba(px, 100, 50, 22)
        let right = Self.rgba(px, 100, 86, 22)
        #expect(left[0] > left[2] + 60, "left edge should be red-dominant: \(left)")
        #expect(right[2] > right[0] + 60, "right edge should be blue-dominant: \(right)")
        #expect(abs(mid[0] - mid[2]) < 25, "midpoint should balance red & blue: \(mid)")
        var prev = left
        for x in 15...86 {
            let cur = Self.rgba(px, 100, x, 22)
            #expect(cur != bgPx, "seam drop to background at x=\(x)")
            #expect(cur[0] <= prev[0] + 2, "red jumped up at x=\(x): prev=\(prev) cur=\(cur)")
            #expect(cur[2] + 2 >= prev[2], "blue dropped at x=\(x): prev=\(prev) cur=\(cur)")
            #expect(abs(cur[0] - prev[0]) <= 12 && abs(cur[2] - prev[2]) <= 12,
                    "step too large (seam or double-blend) at x=\(x): prev=\(prev) cur=\(cur)")
            prev = cur
        }
    }

    @Test("vertical_angle_and_area_gradient_fills_match_expected_direction")
    func verticalAngleAndAreaGradient() throws {
        let poly = Path().moveTo(10, 10).lineTo(90, 10).lineTo(90, 90).lineTo(10, 90).close()
        let area = Area(poly, rule: .nonZero)
        let shape = Shape().fillAreaGradient(area, gradient: .vertical(Self.red, Self.blue))
        let rt = Runtime(state: 0, viewport: Vec2(100, 100), pixelScale: 1) { _, _ in
            el().size(100, 100).bg(Self.black).child(canvas(shape).size(100, 100))
        }
        rt.pageMode()
        let px = try Self.cpuRender(rt.renderFrame(at: 0))
        let top = Self.rgba(px, 100, 50, 15)
        let bot = Self.rgba(px, 100, 50, 85)
        #expect(top[0] > 200 && top[2] < 40, "top of vertical gradient must be red: \(top)")
        #expect(bot[2] > 200 && bot[0] < 40, "bottom of vertical gradient must be blue: \(bot)")
    }

    @Test("radial_gradient_shape_rasterizes_smoothly_without_seams_and_respects_hole")
    func radialGradientShape() throws {
        let donut = "M 10 10 H 90 V 90 H 10 Z M 42 42 H 58 V 58 H 42 Z"
        let grad = ShapeGradient.radial(Vec2(50, 50), radius: 40, [(0, Self.white.alpha(0.6)), (1, Self.blue.alpha(0.6))])
        let shape = Shape().fillSvgGradientWith(donut, rule: .evenOdd, gradient: grad)
        let rt = Runtime(state: 0, viewport: Vec2(100, 100), pixelScale: 1) { _, _ in
            el().size(100, 100).bg(Self.bg).child(canvas(shape).size(100, 100))
        }
        rt.pageMode()
        let frame = rt.renderFrame(at: 0)
        #expect(Self.count(frame, KIND_LAYER) == 0)
        #expect(Self.count(frame, KIND_TRIANGLE) > 20)

        let px = try Self.cpuRender(frame)
        let bgPx = Self.rgba(px, 100, 2, 2)
        #expect(Self.rgba(px, 100, 50, 50) == bgPx, "centre hole must stay background")
        // Outward from the hole (x = 61) to the outer edge (x = 88) at y = 50: white fades to blue.
        let inner = Self.rgba(px, 100, 61, 50)
        let outer = Self.rgba(px, 100, 88, 50)
        #expect(inner[0] > outer[0] + 40, "inner ring should be whiter than outer: inner=\(inner) outer=\(outer)")
        #expect(outer[2] > 100 && outer[0] < 60, "outer ring should be blue: \(outer)")
        var prev = inner
        for x in 62...88 {
            let cur = Self.rgba(px, 100, x, 50)
            #expect(cur != bgPx, "radial seam drop to background at x=\(x)")
            #expect(cur[0] <= prev[0] + 6, "red spiked (double-blend seam) at x=\(x): prev=\(prev) cur=\(cur)")
            prev = cur
        }
    }

    @Test("rect_gradient_uses_analytic_radial_unrotated_and_rotates_directly_without_layer")
    func rectGradientAnalyticAndDirectRotation() throws {
        let shape = Shape().roundedRectGradient([10, 10, 60, 60], radius: 8, gradient: .vertical(Self.red, Self.blue))

        // Unrotated: analytic KIND_RADIAL fast path, zero KIND_LAYER.
        let up = Runtime(state: 0, viewport: Vec2(80, 80), pixelScale: 1) { _, _ in
            canvas(shape).size(80, 80)
        }
        up.pageMode()
        let upFrame = up.renderFrame(at: 0)
        #expect(Self.count(upFrame, KIND_LAYER) == 0)
        #expect(Self.count(upFrame, KIND_RADIAL) == 1)

        // Rotated 90 deg CW: triangulated and turned directly with zero KIND_LAYER; red lands right.
        let rot = Runtime(state: 0, viewport: Vec2(80, 80), pixelScale: 1) { _, _ in
            el().size(80, 80).bg(Self.black).child(canvas(shape).size(80, 80).rotate(.pi / 2))
        }
        rot.pageMode()
        let rotFrame = rot.renderFrame(at: 0)
        #expect(Self.count(rotFrame, KIND_LAYER) == 0, "rotated rect_gradient shape must emit zero KIND_LAYER")
        #expect(Self.count(rotFrame, KIND_TRIANGLE) > 4)
        let px = try Self.cpuRender(rotFrame)
        let right = Self.rgba(px, 80, 64, 40)
        let left = Self.rgba(px, 80, 16, 40)
        #expect(right[0] > 200 && right[2] < 40, "top (red) rotated 90 deg CW lands on right: \(right)")
        #expect(left[2] > 200 && left[0] < 40, "bottom (blue) rotated 90 deg CW lands on left: \(left)")
    }

    @Test("rotated_shape_emits_zero_layers_for_static_and_live_rotation")
    func rotatedShapeZeroLayersStaticAndLive() throws {
        // A red bar extending right from the centre [50, 50] to [90, 50], plus a white stroke.
        let needle = Shape()
            .fillSvg("M 50 44 H 90 V 56 H 50 Z", color: Self.red)
            .strokeSvg("M 50 50 H 88", width: 2, cap: .round, color: Self.white)
        // Upstream drives the turn with `live_rotation`; Swift's production painter does not consume
        // `El.liveRotation` yet (only the reference painter does), so the same frames are driven by an
        // instant `rotate` change instead, which exercises the same per-frame direct-turn path.
        let rt = Runtime(state: Float(0), viewport: Vec2(100, 100), pixelScale: 1) { s, _ in
            el().size(100, 100).bg(Self.black).child(
                canvas(needle).key("needle").size(100, 100).origin(0.5, 0.5).rotate(s)
            )
        }
        rt.pageMode()
        let f0 = rt.renderFrame(at: 0)
        #expect(Self.count(f0, KIND_LAYER) == 0)
        let px0 = try Self.cpuRender(f0)
        #expect(Self.rgba(px0, 100, 75, 50)[0] > 200, "at 0 rad right arm must be lit")
        #expect(Self.rgba(px0, 100, 50, 75)[0] < 10, "at 0 rad bottom arm must be black")

        // Rotate to +90 deg CW: zero KIND_LAYER; the arm now points down.
        rt.update(at: 1.0 / 120.0) { s, tx in s = .pi / 2; tx.instant() }
        let f90 = rt.renderFrame(at: 1.0 / 120.0)
        #expect(Self.count(f90, KIND_LAYER) == 0, "rotated pure shape must emit ZERO KIND_LAYER markers")
        #expect(Self.count(f90, KIND_TRIANGLE) >= 2)
        #expect(Self.count(f90, KIND_SEGMENT) >= 1)
        let px90 = try Self.cpuRender(f90)
        #expect(Self.rgba(px90, 100, 50, 75)[0] > 200, "at +90 deg CW bottom arm must be lit: \(Self.rgba(px90, 100, 50, 75))")
        #expect(Self.rgba(px90, 100, 75, 50)[0] < 10, "at +90 deg CW old right arm must be black")

        // Rotate to 180 deg: the arm points left, still zero KIND_LAYER.
        rt.update(at: 2.0 / 120.0) { s, tx in s = .pi; tx.instant() }
        let f180 = rt.renderFrame(at: 2.0 / 120.0)
        #expect(Self.count(f180, KIND_LAYER) == 0)
        let px180 = try Self.cpuRender(f180)
        #expect(Self.rgba(px180, 100, 25, 50)[0] > 200, "at 180 deg left arm must be lit")
        #expect(Self.rgba(px180, 100, 50, 75)[0] < 10, "at 180 deg bottom arm must be black")
    }

    @Test("rotated_shape_hit_testing_and_parent_clip_and_non_pure_fallback")
    func rotatedShapeHitTestingParentClipAndFallback() throws {
        // 1. A wide bar (80x20) rotated 90 deg CW about its centre: hit testing follows the turned box.
        let bar = Shape().rect([0, 0, 80, 20], color: Self.red)
        let rt = Runtime(state: 0, viewport: Vec2(120, 120), pixelScale: 1) { _, _ in
            el().size(120, 120).child(
                canvas(bar).key("bar").absolute(x: 20, y: 50).size(80, 20).origin(0.5, 0.5).rotate(.pi / 2)
            )
        }
        rt.pageMode()
        let f = rt.renderFrame(at: 0)
        #expect(Self.count(f, KIND_LAYER) == 0)
        // Centre is (60, 60): the turned box spans x 50...70, y 20...100.
        #expect(rt.contains("bar", x: 60, y: 30), "rotated vertical bar must hit at (60, 30)")
        #expect(!rt.contains("bar", x: 30, y: 60), "old upright arm (30, 60) must miss")

        // 2. A rotated shape inside a clipped parent respects the parent clip with zero KIND_LAYER.
        let clipped = Runtime(state: 0, viewport: Vec2(120, 120), pixelScale: 1) { _, _ in
            el().size(120, 120).bg(Self.black).child(
                el().absolute(x: 0, y: 0).size(120, 60).clipSoft(0).child(
                    canvas(bar).absolute(x: 20, y: 50).size(80, 20).origin(0.5, 0.5).rotate(.pi / 2)
                )
            )
        }
        clipped.pageMode()
        let cf = clipped.renderFrame(at: 0)
        #expect(Self.count(cf, KIND_LAYER) == 0)
        let px = try Self.cpuRender(cf)
        #expect(Self.rgba(px, 120, 60, 35)[0] > 200, "inside parent clip (y=35) must paint")
        #expect(Self.rgba(px, 120, 60, 80)[0] < 10, "outside parent clip (y=80) must be clipped")

        // 3. A non-pure element (shape + box fill) still turns through a layer so its fill turns too.
        let boxed = Runtime(state: 0, viewport: Vec2(100, 100), pixelScale: 1) { _, _ in
            canvas(bar).size(80, 20).bg(Self.blue).rotate(0.5)
        }
        boxed.pageMode()
        #expect(Self.count(boxed.renderFrame(at: 0), KIND_LAYER) > 0,
                "element with both box fill and shape must still open KIND_LAYER when rotated")
    }

    @Test("svg_export_emits_defs_for_linear_and_radial_shape_gradients")
    func svgExportEmitsGradientDefs() {
        let shape = Shape()
            .fillSvgGradientWith("M0 0 H40 V40 H0 Z M10 10 H30 V30 H10 Z", rule: .evenOdd,
                                 gradient: .linear(Vec2(0, 0), Vec2(40, 40), [(0, Self.red), (1, Self.blue)]))
            .rectGradient([40, 0, 40, 40], gradient: .radial(Vec2(60, 20), radius: 20, [(0, Self.white), (1, Self.blue)]))
        let rt = Runtime(state: 0, viewport: Vec2(80, 40), pixelScale: 1) { _, _ in
            col().size(80, 40).child(canvas(shape).key("grad").size(80, 40))
        }
        rt.pageMode()
        _ = rt.renderFrame(at: 0)
        let nodes = rt.exportHTMLNodes()
        guard let node = nodes.first(where: { $0.path.hasSuffix("grad") }) else {
            Issue.record("grad node missing from \(nodes.map(\.path))")
            return
        }
        #expect(node.inner.contains("<defs>"), "expected <defs> in \(node.inner)")
        #expect(node.inner.contains("<linearGradient id=\"sg0\""), "expected linearGradient in \(node.inner)")
        #expect(node.inner.contains("<radialGradient id=\"sg1\""), "expected radialGradient in \(node.inner)")
        #expect(node.inner.contains("fill=\"url(#sg0)\""), "expected url(#sg0) in \(node.inner)")
        #expect(node.inner.contains("fill-rule=\"evenodd\""), "expected evenodd in \(node.inner)")
        #expect(node.inner.contains("fill=\"url(#sg1)\""), "expected url(#sg1) in \(node.inner)")
    }

    @Test("reference painter slices gradient ops into triangles")
    func referencePainterSlicesGradients() {
        let shape = Shape().rectGradient([0, 0, 40, 40], gradient: .vertical(Self.red, Self.blue))
        let rt = Runtime(state: 0, viewport: Vec2(40, 40), pixelScale: 1) { _, _ in
            canvas(shape).size(40, 40)
        }
        let scene = rt.frame(at: 0)
        let tris = scene.primitives.filter { $0.kind == .triangle }
        #expect(tris.count > 4)
        #expect(tris.contains { $0.fill.x > 0.8 && $0.fill.z < 0.2 })
        #expect(tris.contains { $0.fill.z > 0.8 && $0.fill.x < 0.2 })
    }
}
