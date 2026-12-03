import Foundation
import Testing
@testable import Rune

/// Ports `render/cpu_boot/conic_tests.rs`, the conic ABI row of `render/abi_tests.rs` and
/// `conic_gradient_css_export` from `runtime/web/export/tests.rs` (upstream 22515128a).
@MainActor
@Suite("Sync3355 Graphics conic gradient (22515128a)")
struct Sync3355GraphicsConicGradientTests {
    private static let red = Color(r: 1, g: 0, b: 0, a: 1)
    private static let green = Color(r: 0, g: 1, b: 0, a: 1)
    private static let blue = Color(r: 0, g: 0, b: 1, a: 1)
    private static let yellow = Color(r: 1, g: 1, b: 0, a: 1)

    private static func wheelStops() -> [(Float, Color)] {
        [(0.0, red), (0.25, green), (0.5, blue), (0.75, yellow), (1.0, red)]
    }

    private static func wheelRuntime(_ angle: Float = 0) -> Runtime<Float> {
        let rt = Runtime<Float>(
            state: angle,
            viewport: Vec2(121, 121),
            pixelScale: 1.0,
            view: { angle, _ in
                el().size(121, 121).rounded(20).conicGradient(center: Vec2(0.5, 0.5), fromAngle: angle, stops: wheelStops())
            }
        )
        rt.clearColor = Color(r: 0, g: 0, b: 0, a: 0)
        return rt
    }

    private static func paintCPU(_ frame: RenderFrame) throws -> [UInt8] {
        var target = CpuBootTarget(width: frame.width, height: frame.height)
        _ = try CpuPainter(threads: 1).paint(CpuBootScene(frame: frame), into: &target)
        return target.toRGBA8Tight()
    }

    private static func px(_ buf: [UInt8], _ x: Int, _ y: Int, width: Int = 121) -> [UInt8] {
        let at = (y * width + x) * 4
        return Array(buf[at..<(at + 4)])
    }

    // MARK: - shade.rs / CPU

    @Test("conic_gradient_cpu_quadrants_and_rotation (conic_tests.rs)")
    func conicGradientCpuQuadrantsAndRotation() throws {
        let rt = Self.wheelRuntime()
        let f0 = rt.renderFrame(at: 0)
        #expect(f0.instances.contains { $0.params.y == KIND_RADIAL && $0.uv.z < 0 })
        let px0 = try Self.paintCPU(f0)
        // Corner outside the 20pt radius is clipped transparent.
        #expect(Self.px(px0, 1, 1)[3] == 0)
        let top = Self.px(px0, 60, 10)
        let right = Self.px(px0, 110, 60)
        let bottom = Self.px(px0, 60, 110)
        let left = Self.px(px0, 10, 60)
        #expect(top[0] >= 250 && top[1] <= 5 && top[2] <= 5 && top[3] == 255, "12 o'clock: \(top)")
        #expect(right[0] <= 5 && right[1] >= 250 && right[2] <= 5 && right[3] == 255, "3 o'clock: \(right)")
        #expect(bottom[0] <= 5 && bottom[1] <= 5 && bottom[2] >= 250 && bottom[3] == 255, "6 o'clock: \(bottom)")
        #expect(left[0] >= 250 && left[1] >= 250 && left[2] <= 5 && left[3] == 255, "9 o'clock: \(left)")
        // Centre pixel (q == 0) resolves cleanly without NaN or a transparent hole.
        #expect(Self.px(px0, 60, 60)[3] == 255)
        // 1:30 diagonal (t = 0.125) blends red and green.
        let ne = Self.px(px0, 95, 25)
        #expect(ne[0] > 100 && ne[1] > 100 && ne[2] < 10 && ne[3] == 255, "1:30 blend: \(ne)")

        var t = 0.016
        for rotated: Float in [.pi / 2, 2 * .pi + .pi / 2, -3 * .pi / 2] {
            rt.update { s, _ in s = rotated }
            let px = try Self.paintCPU(rt.renderFrame(at: t))
            t += 0.016
            let top = Self.px(px, 60, 10)
            let right = Self.px(px, 110, 60)
            let bottom = Self.px(px, 60, 110)
            let left = Self.px(px, 10, 60)
            #expect(right[0] >= 250 && right[1] <= 5 && right[2] <= 5, "rot \(rotated) @ 3h: \(right)")
            #expect(bottom[0] <= 5 && bottom[1] >= 250 && bottom[2] <= 5, "rot \(rotated) @ 6h: \(bottom)")
            #expect(left[0] <= 5 && left[1] <= 5 && left[2] >= 250, "rot \(rotated) @ 9h: \(left)")
            #expect(top[0] >= 250 && top[1] >= 250 && top[2] <= 5, "rot \(rotated) @ 12h: \(top)")
        }

        // Rotating by PI puts red at 6 o'clock and blue at 12 o'clock.
        rt.update { s, _ in s = .pi }
        let pxPi = try Self.paintCPU(rt.renderFrame(at: t))
        let topPi = Self.px(pxPi, 60, 10)
        let botPi = Self.px(pxPi, 60, 110)
        #expect(topPi[2] >= 250 && topPi[0] <= 5, "rot PI @ 12h: \(topPi)")
        #expect(botPi[0] >= 250 && botPi[2] <= 5, "rot PI @ 6h: \(botPi)")
    }

    @Test("conic_gradient_validation_stop_cap_and_direct_angle (conic_tests.rs)")
    func conicGradientValidationStopCapAndDirectAngle() {
        let many: [(Float, Color)] = (0..<18).map { (Float($0) / 17.0, Self.red) }
        let rt = Runtime<Int>(
            state: 0,
            viewport: Vec2(100, 100),
            pixelScale: 1.0,
            view: { _, _ in
                el().size(100, 100)
                    .child(el().size(20, 20).conicGradient(center: Vec2(.nan, 0.5), fromAngle: 0, stops: Self.wheelStops()))
                    .child(el().size(20, 20).conicGradient(center: Vec2(0.5, 0.5), fromAngle: .infinity, stops: Self.wheelStops()))
                    .child(el().size(20, 20).conicGradient(center: Vec2(0.5, 0.5), fromAngle: 0, stops: [GradientStop]()))
                    .child(el().size(20, 20).conicGradient(center: Vec2(0.5, 0.5), fromAngle: 0.25, stops: many))
            }
        )
        let radials = rt.renderFrame(at: 0).instances.filter { $0.params.y == KIND_RADIAL }
        #expect(radials.count == 15, "18 stops capped at 16 stops (15 segments), invalid specs dropped")
        #expect(radials.allSatisfy { $0.uv.z < 0 && abs($0.uv.w - 0.25) < 1e-6 })

        // Wrapping from_angle past TAU applies directly with no spring animation.
        let rot = Self.wheelRuntime(6.2)
        _ = rot.renderFrame(at: 0)
        rot.update { s, _ in s = 0.1 }
        let f = rot.renderFrame(at: 0.016)
        #expect(!rot.isAnimating, "changing conic fromAngle must not start a spring")
        let first = f.instances.first { $0.params.y == KIND_RADIAL }
        #expect(first.map { abs($0.uv.w - 0.1) < 1e-6 } == true, "fromAngle landed directly: \(String(describing: first?.uv.w))")
    }

    @Test("conic El API: invalid input clears an earlier gradient, a lone stop widens to 0...1")
    func conicApiNormalization() {
        let base = El<Int>().radialGradient(stops: [GradientStop(.white, at: 0), GradientStop(.black, at: 1)])
        let cleared = base.conicGradient(center: Vec2(0.5, 0.5), fromAngle: .nan, stops: Self.wheelStops())
        #expect(cleared.runtimeExtra(RenderExtrasKey.radialGradient) == nil)
        let lone = El<Int>().conicGradient(stops: [GradientStop(.white, at: 0.4)])
        let spec = lone.runtimeExtra(RenderExtrasKey.radialGradient) as? RenderRadialGradientSpec
        #expect(spec?.stops.map(\.offset) == [0, 1])
        #expect(spec?.conicFromAngle == 0)
    }

    // MARK: - abi_tests.rs / linear_row_outside guard

    @Test("conic rows are never skipped by linearRowOutside, and the shade path wraps angles")
    func conicRowGuardAndShade() {
        let conic = RenderInstance(
            rect: SIMD4(40, 40, 80, 60),
            radii: .zero,
            fill: SIMD4(1, 0, 0, 1),
            border: SIMD4(0, 0, 1, 1),
            params: SIMD4(2.1, KIND_RADIAL, 1, 2.2),
            uv: SIMD4(40, 30, -1, 0),
            clip: SIMD4(-1e9, -1e9, 1e9, 1e9),
            fade: .zero
        )
        #expect(!CpuBootShade.linearRowOutside(conic, py: 45, x0: 41, x1: 119))
        // Directly above the centre is t = 0; directly right is t = 0.25; directly below t = 0.5.
        var whole = conic
        whole.params = SIMD4(0, KIND_RADIAL, 1, 1)
        let up = CpuBootShade.radial(whole, p: SIMD2(80, 45), inside: true)
        let rightward = CpuBootShade.radial(whole, p: SIMD2(115, 70), inside: true)
        let down = CpuBootShade.radial(whole, p: SIMD2(80, 95), inside: true)
        #expect(abs(up.x - 1) < 1e-4 && abs(up.z) < 1e-4)
        #expect(abs(rightward.x - 0.75) < 1e-3 && abs(rightward.z - 0.25) < 1e-3)
        #expect(abs(down.x - 0.5) < 1e-3 && abs(down.z - 0.5) < 1e-3)
        // Centre pixel stays finite.
        let centre = CpuBootShade.radial(whole, p: SIMD2(80, 70), inside: true)
        #expect(centre.x.isFinite && centre.w == 1)
    }

    // MARK: - GPU

    @Test("conic_gradient_gpu_matches_cpu_and_rotates (conic_tests.rs)")
    func conicGradientGpuMatchesCpuAndRotates() throws {
        #if canImport(Metal)
        guard let renderer = try? OffscreenGPURenderer() else { return }
        let rt = Self.wheelRuntime()
        rt.setSrgbBlend(true)
        for (t, angle) in [(0.0, Float(0)), (0.016, Float.pi / 2)] {
            rt.update { s, _ in s = angle }
            let frame = rt.renderFrame(at: t)
            let cpu = try Self.paintCPU(frame)
            let img = try renderer.renderOffscreen(frame)
            func g(_ x: Int, _ y: Int) -> [UInt8] {
                let p = img.pixel(x: x, y: y)
                return [p.x, p.y, p.z, p.w]
            }
            let top = g(60, 10), right = g(110, 60), bottom = g(60, 110), left = g(10, 60)
            if angle == 0 {
                #expect(top[0] >= 250 && top[1] <= 5 && top[2] <= 5, "GPU 0 @ 12h: \(top)")
                #expect(right[1] >= 250 && right[0] <= 5 && right[2] <= 5, "GPU 0 @ 3h: \(right)")
                #expect(bottom[2] >= 250 && bottom[0] <= 5 && bottom[1] <= 5, "GPU 0 @ 6h: \(bottom)")
                #expect(left[0] >= 250 && left[1] >= 250 && left[2] <= 5, "GPU 0 @ 9h: \(left)")
            } else {
                #expect(right[0] >= 250 && right[1] <= 5 && right[2] <= 5, "GPU PI/2 @ 3h: \(right)")
                #expect(bottom[1] >= 250 && bottom[0] <= 5 && bottom[2] <= 5, "GPU PI/2 @ 6h: \(bottom)")
                #expect(left[2] >= 250 && left[0] <= 5 && left[1] <= 5, "GPU PI/2 @ 9h: \(left)")
                #expect(top[0] >= 250 && top[1] >= 250 && top[2] <= 5, "GPU PI/2 @ 12h: \(top)")
            }
            #expect(g(1, 1)[3] == 0, "GPU clips rounded corner")
            var mismatches = 0
            var samples: [String] = []
            for y in 0..<121 {
                for x in 0..<121 where !(x == 60 && y == 60) {
                    let c = Self.px(cpu, x, y)
                    // The offscreen readback is straight alpha; CpuPainter's target is premultiplied.
                    let s = g(x, y)
                    let p = (0..<3).map { UInt8((Int(s[$0]) * Int(s[3]) + 127) / 255) } + [s[3]]
                    if (0..<4).contains(where: { abs(Int(c[$0]) - Int(p[$0])) > 3 }) {
                        mismatches += 1
                        if samples.count < 6 { samples.append("(\(x),\(y)) cpu=\(c) gpu=\(p)") }
                    }
                }
            }
            #expect(mismatches == 0, "GPU and CpuPainter differed for angle=\(angle): \(mismatches) px, e.g. \(samples)")
        }
        #endif
    }

    // MARK: - runtime/web/export/tests.rs

    @Test("conic_gradient_css_export (export/tests.rs)")
    func conicGradientCssExport() {
        let zero = El<Int>().size(100, 100).conicGradient(center: Vec2(0.5, 0.5), fromAngle: 0, stops: [(0.0, Self.red), (1.0, Self.blue)])
        let rot = El<Int>().size(100, 100).conicGradient(
            center: Vec2(0.25, 0.75), fromAngle: .pi / 2, stops: [(0.0, Self.red), (0.5, Self.blue), (1.0, Self.red)]
        )
        func background(_ el: El<Int>) -> String? {
            var decls: [HTMLCSSExporter.Decl] = []
            HTMLCSSExporter.paint(el, size: (100, 100), into: &decls)
            return decls.first { $0.property == "background" }?.value
        }
        #expect(background(zero) == "conic-gradient(from 0rad at 50% 50%,#ff0000 0%,#0000ff 100%)")
        #expect(background(rot) == "conic-gradient(from 1.57rad at 25% 75%,#ff0000 0%,#0000ff 50%,#ff0000 100%)")
    }
}
