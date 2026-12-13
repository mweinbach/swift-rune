import Foundation
import Testing
@testable import Rune

/// End-to-end counterparts of runtime/paint/shape/rotate_box_tests.rs.
@Suite("Rotated leaf boxes")
struct RotatedBoxPaintTests {
    private static let red = Color(r: 1, g: 0, b: 0, a: 1)

    private static func frame(_ child: El<Int>, size: Float = 140) -> RenderFrame {
        let rt = Runtime(state: 0, viewport: Vec2(size, size), pixelScale: 1) { _, _ in
            el().size(size, size).bg(.black).child(child)
        }
        return rt.renderFrame(at: 0)
    }

    private static func raster(_ frame: RenderFrame) throws -> [UInt8] {
        let scene = CpuBootScene(frame: frame)
        #expect(scene.needsGpu() == nil)
        var target = CpuBootTarget(width: frame.width, height: frame.height)
        _ = try CpuBoot.paint(scene, into: &target, threads: 1)
        return target.toRGBA8Tight()
    }

    private static func pixel(_ data: [UInt8], _ width: Int, _ p: Vec2) -> SIMD4<UInt8> {
        let i = 4 * (Int(p.y.rounded()) * width + Int(p.x.rounded()))
        return SIMD4(data[i], data[i + 1], data[i + 2], data[i + 3])
    }

    private static func rotated(_ pivot: Vec2, _ x: Float, _ y: Float) -> Vec2 {
        let c = cosf(0.7), s = sinf(0.7)
        return Vec2(pivot.x + c * x - s * y, pivot.y + s * x + c * y)
    }

    @Test("A pill is a single segment, including antialiasing at both ends")
    func pillBar() throws {
        let runtime = Runtime(state: 0, viewport: Vec2(320, 240), pixelScale: 1) { _, _ in
            el().size(320, 240).bg(Color(r: 0.1, g: 0.1, b: 0.1, a: 1))
                .child(el().key("bar").absolute(x: 60, y: 108).size(200, 24).radius(12).bg(.white).rotate(0.7))
        }
        let frame = runtime.renderFrame(at: 0)
        #expect(!frame.instances.contains { $0.params.y == KIND_LAYER })
        let segments = frame.instances.filter { $0.params.y == KIND_SEGMENT }
        #expect(segments.count == 1)
        #expect(segments.first?.params == SIMD4<Float>(12, KIND_SEGMENT, 1, 1))
        let pixels = try Self.raster(frame)
        let bg = Self.pixel(pixels, 320, Vec2(4, 4))
        let pivot = Vec2(160, 120)
        for dx: Float in [-80, 80] {
            let lit = Self.rotated(pivot, dx, 0)
            #expect(Self.pixel(pixels, 320, lit) == .init(repeating: 255))
            let aa = (-25...25).contains { shift in
                let value = Self.pixel(pixels, 320, Vec2(lit.x + Float(shift), lit.y)).x
                return bg.x < value && value < 255
            }
            #expect(aa)
        }
        #expect(Self.pixel(pixels, 320, Vec2(240, 120)) == bg)
    }

    @Test("Chevron bars preserve sharp coverage at fractional scales")
    func chevron() throws {
        for scale: Float in [1, 1.25, 1.5, 2] {
            let rt = Runtime(state: 0, viewport: Vec2(48, 48), pixelScale: scale) { _, _ in
                el().size(48, 48).bg(.black)
                    .child(el().absolute(x: 11, y: 16).size(26, 4).radius(2).bg(.white).rotate(.pi / 4))
                    .child(el().absolute(x: 11, y: 28).size(26, 4).radius(2).bg(.white).rotate(-.pi / 4))
            }
            let frame = rt.renderFrame(at: 0)
            #expect(frame.instances.filter { $0.params.y == KIND_SEGMENT }.count == 2)
            #expect(!frame.instances.contains { $0.params.y == KIND_LAYER })
            let pixels = try Self.raster(frame)
            var lit = false, edge = false
            for i in stride(from: 0, to: pixels.count, by: 4) {
                if min(pixels[i], min(pixels[i + 1], pixels[i + 2])) > 200 { lit = true }
                if pixels[i] > 0 && pixels[i] < 255 { edge = true }
            }
            #expect(lit && edge, "scale \(scale)")
        }
    }

    @Test("Uniform, individual and oversized radii match rounded-rectangle coverage")
    func clippedCorners() throws {
        let box: El<Int> = el().absolute(x: 30, y: 50).size(80, 40).bg(.white).rotate(0.7)
        let pivot = Vec2(70, 70)
        let uniform = Self.frame(box.radius(8))
        #expect(!uniform.instances.contains { $0.params.y == KIND_LAYER })
        #expect(uniform.instances.contains { $0.params.y == KIND_TRIANGLE })
        let px = try Self.raster(uniform)
        #expect(Self.pixel(px, 140, pivot) == .init(repeating: 255))
        #expect(Self.pixel(px, 140, Self.rotated(pivot, 39, -19)).x == 0)
        let corners = try Self.raster(Self.frame(box.corners(20, 0, 12, 0)))
        #expect(Self.pixel(corners, 140, Self.rotated(pivot, -37, -17)).x == 0)
        #expect(Self.pixel(corners, 140, Self.rotated(pivot, 37, -17)).x == 255)
        let tall = try Self.raster(Self.frame(
            el().absolute(x: 30, y: 40).size(40, 20).corners(100, 0, 0, 0).bg(.white).rotate(0.7), size: 100))
        #expect(Self.pixel(tall, 100, Self.rotated(Vec2(50, 50), -10, -8)).x > 240)
    }

    @Test("A solid ring covers its fill once, even when the group is translucent")
    func borders() throws {
        let pivot = Vec2(70, 70)
        let ringPoint = Self.rotated(pivot, 0, -17)
        let outerPoint = Self.rotated(pivot, 0, -20)
        let box: El<Int> = el().absolute(x: 30, y: 50).size(80, 40).radius(10).border(6, Self.red).rotate(0.7)
        for filled in [false, true] {
            let frame = Self.frame(filled ? box.bg(.white) : box)
            #expect(!frame.instances.contains { $0.params.y == KIND_LAYER })
            let px = try Self.raster(frame)
            #expect(Self.pixel(px, 140, pivot) == (filled ? SIMD4(repeating: 255) : SIMD4(0, 0, 0, 255)))
            #expect(Self.pixel(px, 140, ringPoint) == SIMD4(255, 0, 0, 255))
            let edge = Self.pixel(px, 140, outerPoint)
            #expect(edge.y <= 2 && edge.z <= 2)
        }
        let faded = Self.frame(box.bg(.white).opacity(0.5))
        let layers = faded.instances.filter { $0.params.y == KIND_LAYER }
        #expect(layers.count == 1)
        #expect(layers.first?.border.y == 0)
        #expect(layers.first?.fill.w == 0.5)
        let px = try Self.raster(faded)
        let mid = Self.pixel(px, 140, pivot)
        #expect((111...144).contains(mid.x) && mid.x == mid.y && mid.x == mid.z)
        let edge = Self.pixel(px, 140, ringPoint)
        #expect((111...144).contains(edge.x) && edge.y <= 2 && edge.z <= 2)
        let tip = Self.pixel(px, 140, Self.rotated(pivot, 30, 16))
        #expect(tip.x > 100, "The unturned opacity group includes the rotated extremities")
    }

    @Test("Subpixel widths fall back to triangles and solid borders can close the whole box")
    func narrow() {
        var draws: [RenderInstance] = []
        var marks: [UInt32] = []
        func append(_ size: SIMD2<Float>, width: Float, radius: Float) {
            RotatedBoxPaint.push(rect: SIMD4(100, 100, size.x, size.y), radii: SIMD4(repeating: radius),
                fill: SIMD4(repeating: 1), border: SIMD4(1, 0, 0, 1), width: width, opacity: 1,
                turn: (angle: 0.7, pivot: SIMD2(100, 100)), clip: NO_CLIP, fade: .zero,
                instances: &draws, marks: &marks)
        }
        append(SIMD2(14, 0.75), width: 0, radius: 0)
        #expect(draws.count == 2 && draws.allSatisfy { $0.params.y == KIND_TRIANGLE })
        append(SIMD2(20, 80), width: 10, radius: 10)
        #expect(draws.count == 3)
        #expect(draws.last?.params == SIMD4<Float>(10, KIND_SEGMENT, 1, 1))
        #expect(draws.last?.fill == SIMD4<Float>(1, 0, 0, 1))
        append(SIMD2(20, 20), width: 0, radius: 10)
        #expect(draws.last?.radii.x == draws.last?.radii.z)
        #expect(draws.last?.radii.y == draws.last?.radii.w)
        append(SIMD2(.infinity, 0), width: 1, radius: 0)
        #expect(draws.count == 4 && marks.count == draws.count)
    }

    @Test("Press routing and the origin follow the rotated element")
    func hitTesting() throws {
        let rt = Runtime(state: 0, viewport: Vec2(240, 240), pixelScale: 1) { _, _ in
            el().size(240, 240).child(
                el().key("bar").absolute(x: 40, y: 110).size(160, 20)
                    .radius(10).bg(.white).rotate(0.7).onPress { (hits: inout Int) in hits += 1 })
        }
        #expect(!rt.renderFrame(at: 0).instances.contains { $0.params.y == KIND_LAYER })
        let hit = Self.rotated(Vec2(120, 120), 60, 0)
        #expect(rt.contains("bar", x: hit.x, y: hit.y))
        #expect(!rt.contains("bar", x: 180, y: 120))
        for (index, point) in [Vec2(180, 120), hit].enumerated() {
            let now = Double(index + 1)
            rt.pointerMove(to: point, at: now)
            rt.pointerDown(at: point, at: now)
            rt.pointerUp(at: point, at: now + 0.01)
            _ = rt.renderFrame(at: now + 0.02)
            #expect(rt.state == index)
        }
        let scaled = Runtime(state: 0, viewport: Vec2(200, 200), pixelScale: 1) { _, _ in
            el().size(200, 200).bg(.black).child(
                el().key("piv").absolute(x: 100, y: 100).size(40, 10).bg(.white)
                    .origin(0, 0).scale(1.5).rotate(.pi / 2))
        }
        let frame = scaled.renderFrame(at: 0)
        #expect(!frame.instances.contains { $0.params.y == KIND_LAYER })
        let px = try Self.raster(frame)
        #expect(Self.pixel(px, 200, Vec2(92, 150)) == SIMD4(repeating: 255))
        #expect(Self.pixel(px, 200, Vec2(150, 107)) == SIMD4(0, 0, 0, 255))
        #expect(scaled.contains("piv", x: 92, y: 150))
        #expect(!scaled.contains("piv", x: 150, y: 107))
    }

    @Test("Parent clip coverage and retained commands survive entering and leaving rotation")
    func parentClipAndRetainedAngle() throws {
        let frame = Self.frame(el().absolute(x: 20, y: 20).size(80, 80).clipRounded(40)
            .child(el().absolute(x: -10, y: 32).size(100, 16).bg(Self.red).rotate(0.7)), size: 120)
        #expect(!frame.instances.contains { $0.params.y == KIND_LAYER && $0.border.y != 0 })
        let px = try Self.raster(frame)
        #expect(Self.pixel(px, 120, Vec2(60, 60)) == SIMD4(255, 0, 0, 255))
        #expect(Self.pixel(px, 120, Self.rotated(Vec2(60, 60), 44, 0)) == SIMD4(0, 0, 0, 255))

        struct State { var angle: Float = 0; var tick = 0 }
        let runtime = Runtime(state: State(), viewport: Vec2(160, 120), pixelScale: 1) { state, _ in
            el().size(160, 120).bg(.black)
                .child(el().key("bar").absolute(x: 30, y: 50).size(80, 16).radius(8).bg(.white).rotate(state.angle))
                .child(el().key("tick").absolute(x: 4, y: 4).size(8, 8).bg(state.tick.isMultiple(of: 2) ? Self.red : .white))
        }
        runtime.setPaintKeepStrict(true)
        _ = runtime.renderFrame(at: 0)
        let samples: [Float] = [0.7, 0.7, 1.1, 0, 0]
        var first: RenderInstance?
        for (step, angle) in samples.enumerated() {
            let t = Double(step + 1) / 60
            runtime.update(at: t) { state, tx in state.angle = angle; state.tick += 1; tx.instant() }
            let frame = runtime.renderFrame(at: t)
            #expect(CpuBootScene(frame: frame).needsGpu() == nil)
            let segment = frame.instances.first { $0.params.y == KIND_SEGMENT }
            #expect((segment == nil) == (angle == 0))
            if step == 0 { first = segment }
            if step == 1 { #expect(first == segment) }
            if step == 2 { #expect(first != segment) }
        }
    }

    @Test("Unsupported decorations keep the original layer and GPU fallback")
    func fallbacks() {
        let plain: El<Int> = el().size(40, 20).bg(.white).rotate(0.7)
        let cases: [(String, El<Int>)] = [
            ("subtree", plain.child(el().size(8, 8).bg(Self.red))),
            ("text", text("hi").size(40, 20).bg(.white).rotate(0.7)),
            ("gradient", el().size(40, 20).gradient(Self.red, .white).rotate(0.7)),
            ("backdrop blur", plain.backdropBlur(6)),
            ("blur", plain.blur(4)),
            ("continuous corners", plain.radius(8).continuousCorners()),
            ("slant", plain.slant(0.3)),
            ("explicit focus", plain.focusable()),
            ("dashed", plain.dashedBorder(2, Self.red, dash: 4, gap: 2)),
            ("side border", plain.borderSides(top: 2, bottom: 2, color: Self.red)),
            ("shape and fill", canvas(Shape().rect([0, 0, 20, 10], color: Self.red))
                .size(40, 20).bg(.black).rotate(0.7))
        ]
        for (name, leaf) in cases {
            let frame = Self.frame(leaf, size: 100)
            #expect(frame.instances.contains { $0.params.y == KIND_LAYER && abs($0.border.y) > 0.000001 }, "\(name)")
            #expect(CpuBootScene(frame: frame).needsGpu() == .rotatedLayer, "\(name)")
        }
    }
}
