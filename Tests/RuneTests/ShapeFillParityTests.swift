import Foundation
import Testing
@testable import Rune

@Suite("Solid shape fill parity")
struct ShapeFillParityTests {
    private typealias Point = SIMD2<Float>
    private typealias Triangle = ShapeTriangulate.Triangle
    private let clip = SIMD4<Float>(3.5, 4.25, 340, 140)
    private let widths = SIMD4<Float>(2, 4, 6, 8)
    private let palette: [SIMD4<Float>] = [SIMD4(1, 0, 0, 1), SIMD4(0, 0, 0.5, 0.5), .zero]

    static func sparkline(_ count: Int, _ w: Float, _ h: Float) -> [Vec2] {
        var vertices: [Vec2] = []
        for i in 0..<count {
            let wave = sinf(Float(i) * 0.37) * 0.35 + cosf(Float(i) * 1.13) * 0.2
            let y = h * (0.5 - max(-0.45, min(0.45, wave)))
            vertices.append(Vec2(w * (Float(i) / Float(count - 1)), y))
        }
        vertices.append(Vec2(w, h))
        vertices.append(Vec2(0, h))
        return vertices
    }

    /// Per-ear reference. The optimized path must agree in all 32 lanes,
    /// including signed zero, uncovered edge masks and packed fade distances.
    private func reference(
        _ vertices: [Vec2], _ triangles: [Triangle], aa: Bool, at: (Vec2) -> Point
    ) -> [RenderInstance] {
        func survives(_ a: Point, _ b: Point, _ c: Point) -> Bool {
            let ordered = a.x > b.x || (a.x == b.x && a.y > b.y) ? (b, a) : (a, b)
            let edge = ordered.1 - ordered.0, tip = c - ordered.0
            let side = edge.x * tip.y - edge.y * tip.x
            return side != 0 && side.isFinite
        }
        func bounds(_ x: Float, _ y: Float, _ z: Float) -> (Float, Float) {
            var low = x, high = x
            for value in [y, z] where !value.isNaN {
                if low.isNaN || value <= low { low = value }
                if high.isNaN || value >= high { high = value }
            }
            return (low, high - low)
        }
        var out: [RenderInstance] = []
        for (i, triangle) in triangles.enumerated() {
            let xyz = triangle.indices.map { at(vertices[$0]) }
            let a = xyz[0], b = xyz[1], c = xyz[2]
            let mask = aa ? triangle.aaMask : 0
            if mask == 0 && !(survives(a, b, c) && survives(b, c, a) && survives(c, a, b)) { continue }
            let x = bounds(a.x, b.x, c.x), y = bounds(a.y, b.y, c.y)
            out.append(RenderInstance(rect: SIMD4(x.0, y.0, x.1, y.1), radii: SIMD4(a.x, a.y, b.x, b.y),
                fill: palette[i % palette.count], params: SIMD4(Float(mask), KIND_TRIANGLE, 0, 1),
                uv: SIMD4(c.x, c.y, 0, 0), clip: clip, fade: packFade(width: widths, origin: clip, clip: clip)))
        }
        return out
    }

    private func paint(
        _ vertices: [Vec2], _ triangles: [Triangle], aa: Bool, at: (Vec2) -> Point
    ) -> [RenderInstance] {
        var out: [RenderInstance] = []
        let fade = packFade(width: widths, origin: clip, clip: clip)
        ShapeSolidPaint.triangles(vertices, triangles, antiAlias: aa, at: at, fill: { palette[$0 % palette.count] }) {
            out.append(ShapeGradientPaint.triangleInstance($0, $1, $2, aa: $3, fill: $4, clip: clip, fade: fade))
        }
        return out
    }

    private func equalBytes(_ a: [RenderInstance], _ b: [RenderInstance]) -> Bool {
        a.withUnsafeBytes { lhs in b.withUnsafeBytes { rhs in lhs.elementsEqual(rhs) } }
    }

    @Test("Per-ear output is byte-identical for direct, snapped and rotated fills")
    func instanceBytes() {
        let corners = [Vec2(0, 0), Vec2(40, 0), Vec2(40, 20), Vec2(0, 20)]
        let edge = [
            Vec2(0, 0), Vec2(0, 1e-5), Vec2(100, 0),
            Vec2(10, 10), Vec2(20, 10), Vec2(30, 10),
            Vec2(0, 20), Vec2(100, 20), Vec2(50, 20 + 1e-6),
            Vec2(-0.0, -0.0), Vec2(15, -0.0), Vec2(7.5, 12),
            Vec2(.nan, 5), Vec2(10, 5), Vec2(5, 15),
            Vec2(.infinity, 0), Vec2(10, -.infinity), Vec2(20, 10), Vec2(.nan, .infinity)
        ]
        let cases: [Triangle] = [
            ([0, 1, 2], 7), ([0, 1, 2], 0), ([3, 4, 5], 0), ([3, 4, 5], 5),
            ([6, 7, 8], 0), ([6, 7, 8], 2), ([9, 10, 11], 7),
            ([12, 13, 14], 0), ([12, 13, 14], 3), ([15, 16, 17], 0), ([15, 16, 17], 1)
        ]
        var meshes: [([Vec2], [Triangle])] = [
            ([], []), (Array(corners.prefix(3)), [([0, 1, 2], 7)]),
            (corners, [([0, 1, 2], 3), ([0, 2, 3], 6)]), (edge, cases),
            Shape.triangulateCompound([corners, [Vec2(10, 5), Vec2(20, 5), Vec2(20, 10), Vec2(10, 10)]], rule: .evenOdd)
        ]
        for count in [60, 140, 200] {
            let poly = Self.sparkline(count, Float(count) * 1.5, 32)
            meshes.append((poly, Shape.triangulate(poly)))
        }
        for (vertices, triangles) in meshes {
            for mode in 0...3 {
                func at(_ v: Vec2) -> Point {
                    if mode == 0 { return Point(v.x, v.y) }
                    let x = v.x * 1.25, y = v.y * 1.5
                    let px = Point(11.375 + (mode == 2 ? PixelSnap.quantizePx(x) : x),
                                   7.125 + (mode == 2 ? PixelSnap.quantizePx(y) : y))
                    return mode == 3 ? ShapeGradientPaint.rotPx(px, Point(90.5, 42.25), sinf(0.43), cosf(0.43)) : px
                }
                for aa in [false, true] {
                    let expected = reference(vertices, triangles, aa: aa, at: at)
                    let got = paint(vertices, triangles, aa: aa, at: at)
                    #expect(equalBytes(got, expected), "\(vertices.count) vertices, transform \(mode), AA \(aa)")
                }
            }
        }
    }

    @Test("Shared transforms run once, even while drawing another mesh recursively")
    func transformReuseAndScratch() {
        func at(_ p: Vec2) -> Point { Point(p.x, p.y) }
        let inner = Self.sparkline(24, 80, 20)
        let innerTriangles = Shape.triangulate(inner)
        for count in [60, 140, 200] {
            let verts = Self.sparkline(count, 240, 48)
            let tris = Shape.triangulate(verts)
            var calls = 0, nested: [RenderInstance] = []
            let draws = paint(verts, tris, aa: true) {
                calls += 1
                if calls == 5 { nested = paint(inner, innerTriangles, aa: true, at: at) }
                return at($0)
            }
            #expect(calls == verts.count)
            #expect(draws.count == tris.count)
            #expect(equalBytes(draws, reference(verts, tris, aa: true, at: at)))
            #expect(equalBytes(nested, reference(inner, innerTriangles, aa: true, at: at)))
        }
        let unshared = (0..<12).map { Vec2(Float($0 * 5), Float(($0 % 3) * 8)) }
        let ears: [Triangle] = (0..<4).map { ([$0 * 3, $0 * 3 + 1, $0 * 3 + 2], 7) }
        for count in [1, 4] {
            var transformed = 0
            let result = paint(unshared, Array(ears.prefix(count)), aa: true) {
                transformed += 1
                return at($0)
            }
            #expect(transformed == count * 3)
            #expect(result.count == count)
        }
        let n = ShapeSolidPaint.maxRetainedVertices + 512
        let vertices: [Vec2] = (0..<n).map {
            let phi = Float(2 * Double.pi) * (Float($0) / Float(n))
            return Vec2(cosf(phi), sinf(phi))
        }
        let triangles: [Triangle] = (1..<(n - 1)).map { ([0, $0, $0 + 1], 7) }
        let drawn = paint(vertices, triangles, aa: true, at: at)
        #expect(equalBytes(drawn, reference(vertices, triangles, aa: true, at: at)))
        ShapeSolidPaint.withVertices { points in
            #expect(points.isEmpty)
            #expect(points.capacity <= ShapeSolidPaint.maxRetainedVertices)
            points.reserveCapacity(32)
        }
        ShapeSolidPaint.clearScratch()
        ShapeSolidPaint.withVertices { #expect($0.capacity == 0) }
    }

    @Test("A hard-edged collinear batch allocates no output instances")
    func noEmptyAllocation() {
        let shared = [Vec2(0, 0), Vec2(10, 0), Vec2(20, 0)]
        let direct = (0..<4096).flatMap { y in shared.map { Vec2($0.x, Float(y)) } }
        let repeated = Array<Triangle>(repeating: ([0, 1, 2], 0), count: 4096)
        let crisp = Array<Triangle>(repeating: ([0, 1, 2], 7), count: 4096)
        let separate: [Triangle] = (0..<4096).map { ([$0 * 3, $0 * 3 + 1, $0 * 3 + 2], 0) }
        for (vertices, tris, aa) in [(shared, repeated, true), (shared, crisp, false), (direct, separate, true)] {
            let draws = paint(vertices, tris, aa: aa) { Point($0.x, $0.y) }
            #expect(draws.isEmpty && draws.capacity == 0)
        }
    }

    @Test("Only visible finite ready triangles claim a quantized shared edge")
    func readyEdges() {
        let pts = [
            Vec2(0, 0), Vec2(10, 0), Vec2(10, 10),
            Vec2(0, 0), Vec2(10.002, 10.002), Vec2(0, 10),
            Vec2(0, 0), Vec2(10, 0), Vec2(.infinity, 10)
        ]
        var masks = [UInt32]()
        ShapeSolidPaint.ready(pts, palette: [SIMD4(repeating: 1)], at: { Point($0.x, $0.y) }) { _, _, _, mask, _ in
            masks.append(mask)
        }
        #expect(masks == [3, 6])
        masks.removeAll()
        ShapeSolidPaint.ready(pts, palette: [SIMD4(repeating: 1), .zero], at: { Point($0.x, $0.y) }) { _, _, _, mask, _ in
            masks.append(mask)
        }
        #expect(masks == [7])
        let shape = Shape().triangles(pts, colors: [.white, .transparent, .white])
        let rt = Runtime(state: 0, viewport: Vec2(24, 24), pixelScale: 1) { _, _ in canvas(shape).size(24, 24) }
        let gpu = rt.renderFrame(at: 0).instances.filter { $0.params.y == KIND_TRIANGLE }
        #expect(gpu.count == 1 && gpu.first?.params.x == 7)
        let cpu = rt.frame(at: 0).primitives.filter { $0.kind == .triangle }
        #expect(cpu.count == 1)
    }
}
