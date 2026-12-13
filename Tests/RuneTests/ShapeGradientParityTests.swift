import Foundation
import Testing
@testable import Rune

/// Slow, two-sided clipping is intentionally kept here as an independent
/// check on skipped half-planes, lazy band fills and compact clip polygons.
@Suite("Gradient shape paint parity")
struct ShapeGradientParityTests {
    private typealias Point = SIMD2<Float>
    private typealias Ink = SIMD4<Float>
    private typealias Stop = (Float, Ink)
    private typealias Triangle = ShapeTriangulate.Triangle
    private typealias Mesh = ([Vec2], [Triangle])

    private let red = Color(r: 1, g: 0, b: 0, a: 1)
    private let blue = Color(r: 0, g: 0, b: 1, a: 1)
    private let clip = SIMD4<Float>(3.5, 4.25, 340, 140)
    private let fade = SIMD4<UInt32>(0x12345678, 0x89abcdef, 0, 0x13579)

    private func many(_ count: Int) -> [(Float, Color)] {
        var stops: [(Float, Color)] = []
        for i in 0..<count {
            let t = Float(i) / Float(max(count - 1, 1))
            let color = Color(r: t, g: 1 - t, b: Float(i % 3) / 2, a: Float(i % 5) / 4)
            stops.append((t, color))
        }
        return stops
    }

    private func premultiplied(_ gradient: ShapeGradient, _ opacity: Float, _ srgb: Bool) -> [Stop] {
        gradient.stops.map { stop in
            let c = stop.color.simd4(srgb: srgb)
            let a = max(0, min(1, opacity * c.w))
            return (stop.offset, Ink(c.x * a, c.y * a, c.z * a, a))
        }
    }

    private func sample(_ stops: [Stop], _ t: Float) -> Ink {
        if t <= stops[0].0 { return stops[0].1 }
        let last = stops[stops.count - 1]
        if t >= last.0 { return last.1 }
        for i in 1..<stops.count {
            let (t0, c0) = stops[i - 1], (t1, c1) = stops[i]
            if t < t1 || (t <= t1 && t1 > t0 + 1e-6) {
                let u: Float = t1 <= t0 + 1e-6 ? 1 : min(1, max(0, (t - t0) / (t1 - t0)))
                return c0 + (c1 - c0) * u
            }
        }
        return last.1
    }

    private func cuts(_ stops: [Stop], length: Float) -> [Float] {
        var steps: [Int] = []
        for i in 1..<stops.count {
            let dt = stops[i].0 - stops[i - 1].0
            guard dt > 1e-6 else { steps.append(0); continue }
            let diff = stops[i].1 - stops[i - 1].1
            let delta = max(abs(diff.x), abs(diff.y), abs(diff.z), abs(diff.w))
            let bands = delta <= 0.0001 ? 1 : Int(min(256, min(ceilf(delta * 96), ceilf(dt * length / 2))))
            steps.append(max(1, bands))
        }
        let scale = min(1, Float(256) / Float(max(1, steps.reduce(0, +))))
        var result = [stops[0].0]
        for (i, count) in steps.enumerated() where count > 0 {
            let n = max(1, Int((Float(count) * scale).rounded()))
            let t0 = stops[i].0, t1 = stops[i + 1].0
            for j in 1...n {
                let t = t0 + (t1 - t0) * (Float(j) / Float(n))
                if t > result[result.count - 1] + 1e-6 { result.append(t) }
            }
        }
        if let last = stops.last, last.0 > result[result.count - 1] + 1e-6 { result.append(last.0) }
        return result
    }

    private struct Vertex {
        let point: Point
        let t: Float
        let aa: Bool
    }

    private func clipped(_ input: [Vertex], at cut: Float, above: Bool) -> [Vertex] {
        if input.count < 3 { return [] }
        var polygon: [Vertex] = []
        for i in input.indices {
            let p = input[i], q = input[(i + 1) % input.count]
            let keepP = above ? p.t >= cut : p.t <= cut
            let keepQ = above ? q.t >= cut : q.t <= cut
            if keepP { polygon.append(p) }
            if keepP == keepQ { continue }
            let (a, b) = p.t <= q.t ? (p, q) : (q, p)
            let d = b.t - a.t
            let u: Float = abs(d) <= 1e-12 ? 0 : min(1, max(0, (cut - a.t) / d))
            polygon.append(Vertex(point: a.point + (b.point - a.point) * u, t: cut, aa: !keepP && p.aa))
        }
        var write = 0
        for i in polygon.indices {
            let delta = polygon[i].point - polygon[(i + 1) % polygon.count].point
            if abs(delta.x) <= 1e-5 && abs(delta.y) <= 1e-5 { continue }
            polygon[write] = polygon[i]
            write += 1
        }
        return Array(polygon.prefix(write))
    }

    private func linearReference(_ mesh: Mesh, points: [Point], starts: Point, ends: Point, stops: [Stop]) -> [RenderInstance] {
        let axis = ends - starts
        let lengthSquared = axis.x * axis.x + axis.y * axis.y
        let scale = 1 / lengthSquared
        let bands = cuts(stops, length: lengthSquared.squareRoot())
        let low = bands[0], high = bands[bands.count - 1]
        let first = stops[0].1, last = stops[stops.count - 1].1
        var draws: [RenderInstance] = []

        func fan(_ polygon: [Vertex], fill: Ink, directMask: UInt32? = nil) {
            guard fill.w > 0.0005, polygon.count >= 3 else { return }
            let a = polygon[0]
            for j in 1..<(polygon.count - 1) {
                let b = polygon[j], c = polygon[j + 1]
                let ab = b.point - a.point, ac = c.point - a.point
                let cross = ab.x * ac.y - ab.y * ac.x
                guard cross.isFinite, abs(cross) >= 1e-4 else { continue }
                var mask: UInt32 = b.aa ? 2 : 0
                if j == 1 && a.aa { mask |= 1 }
                if j + 2 == polygon.count && c.aa { mask |= 4 }
                draws.append(ShapeGradientPaint.triangleInstance(a.point, b.point, c.point, aa: directMask ?? mask,
                                                                  fill: fill, clip: clip, fade: fade))
            }
        }

        for triangle in mesh.1 {
            let base = triangle.indices.enumerated().map { (lane, index) in
                let delta = points[index] - starts
                let t = (delta.x * axis.x + delta.y * axis.y) * scale
                return Vertex(point: points[index], t: t, aa: triangle.aaMask & (1 << lane) != 0)
            }
            guard base.allSatisfy({ $0.t.isFinite }) else { continue }
            let minT = min(base[0].t, base[1].t, base[2].t)
            let maxT = max(base[0].t, base[1].t, base[2].t)
            // The two outlying solid regions call ref_emit_tri with the
            // original mask. Only clipped fans reconstruct the three edge bits.
            if maxT <= low { fan(base, fill: first, directMask: UInt32(triangle.aaMask)); continue }
            if minT >= high { fan(base, fill: last, directMask: UInt32(triangle.aaMask)); continue }
            if minT < low { fan(clipped(base, at: low, above: false), fill: first) }
            for k in 1..<bands.count {
                let left = bands[k - 1], right = bands[k]
                if left >= maxT { break }
                if right <= minT { continue }
                let ink = sample(stops, (left + right) * 0.5)
                if ink.w <= 0.0005 { continue }
                let lower = clipped(base, at: left, above: true)
                fan(clipped(lower, at: right, above: false), fill: ink)
            }
            if maxT > high { fan(clipped(base, at: high, above: true), fill: last) }
        }
        return draws
    }

    private func paint(
        _ mesh: Mesh, _ gradient: ShapeGradient, opacity: Float, srgb: Bool, at: (Vec2) -> Point
    ) -> [RenderInstance] {
        var draws: [RenderInstance] = []
        ShapeGradientPaint.gradientTriangles(verts: mesh.0, tris: mesh.1, at: at, atUpright: at, directTurn: nil,
                                              gradient: gradient, opacity: opacity, srgb: srgb) {
            draws.append(ShapeGradientPaint.triangleInstance($0, $1, $2, aa: $3, fill: $4, clip: clip, fade: fade))
        }
        return draws
    }

    private func equalBytes(_ a: [RenderInstance], _ b: [RenderInstance]) -> Bool {
        a.withUnsafeBytes { x in b.withUnsafeBytes { y in x.elementsEqual(y) } }
    }

    @Test func solidRegionsRetainTheInputMaskAndInteriorBandsUseEdgeBits() {
        let mesh: Mesh = ([Vec2(10, 10), Vec2(18, 10), Vec2(14, 14)], [([0, 1, 2], 15)])
        let outside = ShapeGradient.linear(Vec2(0, 0), Vec2(100, 0), [(0.5, red), (1, blue)])
        let inside = ShapeGradient.linear(Vec2(0, 0), Vec2(100, 0), [(0, red), (0.25, red), (0.25, blue), (1, blue)])
        for (gradient, expected) in [(outside, Float(15)), (inside, Float(7))] {
            let draws = paint(mesh, gradient, opacity: 1, srgb: true) { Point($0.x, $0.y) }
            #expect(draws.map(\.params.x) == [expected])
        }
    }

    @Test("Skipping intersect-free half-planes preserves emitted bytes")
    func linearBytes() {
        let boundary = [
            Vec2(10, 10), Vec2(18, 10), Vec2(14, 14),
            Vec2(0, 0), Vec2(0, 1e-5), Vec2(100, 0),
            Vec2(0, 0), Vec2(1.2e-5, 0), Vec2(0.6e-5, 0.6e-5),
            Vec2(24.99999, 0), Vec2(25.00001, 0), Vec2(75, 50),
            Vec2(0, 0), Vec2(100, 0), Vec2(50, 0.5e-6),
            Vec2(0, 0), Vec2(100, 0), Vec2(50, 1.5e-6),
            Vec2(25, 0), Vec2(50, 0), Vec2(37.5, 40),
            Vec2(.nan, 10), Vec2(20, 10), Vec2(15, 30),
            Vec2(.infinity, 5), Vec2(20, 5), Vec2(10, 25),
            Vec2(5, 1e30), Vec2(6, -1e30), Vec2(7, 0)
        ]
        let sparse: [Triangle] = [
            ([0, 1, 2], 7), ([0, 1, 2], 15), ([3, 4, 5], 7), ([6, 7, 8], 5), ([9, 10, 11], 7),
            ([12, 13, 14], 3), ([15, 16, 17], 6), ([18, 19, 20], 7), ([21, 22, 23], 7),
            ([24, 25, 26], 5), ([27, 28, 29], 3)
        ]
        let hole = Shape.triangulateCompound([
            [Vec2(10, 10), Vec2(110, 10), Vec2(110, 110), Vec2(10, 110)],
            [Vec2(40, 40), Vec2(80, 40), Vec2(80, 80), Vec2(40, 80)]
        ], rule: .evenOdd)
        var meshes: [Mesh] = [(boundary, sparse), hole]
        for samples in [60, 140, 200] {
            let poly = ShapeFillParityTests.sparkline(samples, Float(samples) * 1.5, 48)
            meshes.append((poly, Shape.triangulate(poly)))
        }
        let steps: [(Float, Color)] = [(0, red), (0.25, red), (0.25, blue), (0.5, blue), (0.5, red), (1, red)]
        let gradual: [(Float, Color)] = [(0.2, blue.alpha(0.34)), (0.8, blue.alpha(0.02))]
        let gradients: [ShapeGradient] = [
            .linear(Vec2(0, 0), Vec2(100, 0), steps),
            .linear(Vec2(0, 0), Vec2(0, 64), gradual),
            .linear(Vec2(0, 0), Vec2(120, 80), many(3)),
            .linear(Vec2(12, 2), Vec2(100, 0), many(8)),
            .linear(Vec2(2, 3), Vec2(110, 7), many(12)),
            .linear(Vec2(0, 0), Vec2(100, 0), [(0.5, red), (0.5, blue)])
        ]
        for gradient in gradients {
            guard case let .linear(start, end) = gradient.kind else { continue }
            for mesh in meshes {
                for srgb in [true, false] {
                    let opacity: Float = srgb ? 1 : 0.65
                    func transform(_ p: Vec2) -> Point {
                        if srgb { return Point(p.x, p.y) }
                        let q = Point(11.375 + p.x * 1.25, 7.125 + p.y * 1.5)
                        return ShapeGradientPaint.rotPx(q, Point(80, 50), sinf(0.42), cosf(0.42))
                    }
                    let reference = linearReference(mesh, points: mesh.0.map(transform), starts: transform(start),
                        ends: transform(end), stops: premultiplied(gradient, opacity, srgb))
                    let got = paint(mesh, gradient, opacity: opacity, srgb: srgb, at: transform)
                    #expect(equalBytes(got, reference), "\(mesh.0.count) vertices, \(gradient.stops.count) stops, sRGB \(srgb)")
                }
            }
        }
    }

    @Test("Short ramps stay inline and analytical rectangles stream exact stop spans")
    func rectangleSpans() {
        let rect: Ink = Ink(12, 18, 64, 40)
        let radii: Ink = Ink(4, 6, 2, 8)
        let origin = Point(10, 14), scale = Point(2, 2)
        let center = Vec2(30, 25)
        let gradients: [ShapeGradient] = [
            .linearAngle(.pi, many(0)), .linear(.zero, Vec2(10, 0), many(0)),
            .linearAngle(.pi, many(1)), .vertical(red, blue), .vertical(.transparent, .transparent),
            .linearAngle(0.75, many(3)), .linearAngle(.pi / 2, many(5)),
            .radial(center, radii: Vec2(18, 12), many(2)), .radial(center, radius: 20, many(8)),
            .linearAngle(.pi, many(9)), .linearAngle(.pi, many(12)),
            .linear(.zero, Vec2(60, 40), [(0, red), (1, blue)]),
            ShapeGradient.radial(center, radii: Vec2(18, 12), many(4)).rotated(0.5, pivot: center)
        ]
        for gradient in gradients {
            for opacity: Float in [0, 0.65, 1] {
                for srgb in [false, true] {
                    let stops = premultiplied(gradient, opacity, srgb)
                    let inline = ShapeGradientPaint.premulStops(gradient, opacity: opacity, srgb: srgb)
                    #expect(inline.didSpill == (stops.count > 8))
                    #expect(inline.count == stops.count)
                    for (left, right) in zip(inline, stops) {
                        #expect(left.0.bitPattern == right.0.bitPattern)
                        #expect(left.1 == right.1)
                    }
                    var actual: [RenderInstance] = []
                    let accepted = ShapeGradientPaint.rectSpans(rectPx: rect, origin: origin, k: scale,
                                                              gradient: gradient, opacity: opacity, srgb: srgb) { span in
                        actual.append(RenderInstance(rect: rect, radii: radii, fill: span.fill, border: span.border,
                                                     params: span.params, uv: span.uv, clip: clip, fade: fade))
                    }
                    if stops.count < 2 {
                        #expect(accepted && actual.isEmpty)
                        continue
                    }
                    let uv: Ink
                    switch gradient.kind {
                    case let .linearAngle(angle):
                        let x = sinf(angle), y = -cosf(angle)
                        let span = max(0.001, abs(x) * rect.z + abs(y) * rect.w)
                        uv = Ink(x / span, y / span, 0, 0)
                    case let .radial(p, radius, angle) where abs(angle) <= 1e-6:
                        uv = Ink(origin.x + p.x * scale.x - rect.x, origin.y + p.y * scale.y - rect.y,
                                 radius.x * scale.x, radius.y * scale.y)
                    default:
                        #expect(!accepted && actual.isEmpty)
                        continue
                    }
                    #expect(accepted)
                    var expected: [RenderInstance] = []
                    for i in 1..<stops.count {
                        let (t0, c0) = stops[i - 1], (t1, c1) = stops[i]
                        if c0.w <= 0.0005 && c1.w <= 0.0005 { continue }
                        let params = Ink(t0 + (i > 1 ? 2 : 0), KIND_RADIAL, 0, t1 + (i < stops.count - 1 ? 2 : 0))
                        expected.append(RenderInstance(rect: rect, radii: radii, fill: c0, border: c1, params: params,
                                                       uv: uv, clip: clip, fade: fade))
                    }
                    #expect(equalBytes(actual, expected))
                }
            }
        }
    }

    @Test("Clipping a twelve-vertex polygon preserves all positions, cuts and outgoing edge bits")
    func polygonSpill() {
        let seed = ShapeGradientPaint.ClipVert(p: .zero, t: 0, edgeAA: false)
        var polygon = ShapeGradientPaint.ClipPoly(repeating: seed)
        var result = ShapeGradientPaint.ClipPoly(repeating: seed)
        for i in 0..<12 {
            let phi = Float(2 * Double.pi) * (Float(i) / 12)
            let p = Point(50 + 30 * cosf(phi), 50 + 30 * sinf(phi))
            polygon.append(.init(p: p, t: p.x / 100, edgeAA: i.isMultiple(of: 2)))
            #expect(polygon.didSpill == (i >= 8))
        }
        for cut: Float in [0, 0.5, 1, 0] {
            ShapeGradientPaint.clipPolyT(polygon, &result, cut, keepGE: true)
            let slow = clipped(polygon.map { Vertex(point: $0.p, t: $0.t, aa: $0.edgeAA) }, at: cut, above: true)
            #expect(result.count == slow.count)
            #expect(result.didSpill)
            for (a, b) in zip(result, slow) {
                #expect(a.p.x.bitPattern == b.point.x.bitPattern && a.p.y.bitPattern == b.point.y.bitPattern)
                #expect(a.t.bitPattern == b.t.bitPattern && a.edgeAA == b.aa)
            }
        }
    }

    @Test("Nested linear and elliptical paints preserve both caller buffers")
    func nestedPaint() {
        let innerVertices = ShapeFillParityTests.sparkline(24, 90, 32)
        let outerVertices = ShapeFillParityTests.sparkline(40, 140, 40)
        let inner: Mesh = (innerVertices, Shape.triangulate(innerVertices))
        let outer: Mesh = (outerVertices, Shape.triangulate(outerVertices))
        let nested = ShapeGradient.radial(Vec2(30, 15), radii: Vec2(24, 16), many(8)).rotated(0.5, pivot: Vec2(30, 15))
        let main = ShapeGradient.vertical(red.alpha(0.5), blue.alpha(0.2))
        let at: (Vec2) -> Point = { Point($0.x, $0.y) }
        let shift: (Vec2) -> Point = { Point($0.x + 5, $0.y + 3) }
        var innerDraws: [RenderInstance] = []
        var invoked = false
        let outerDraws = paint(outer, main, opacity: 1, srgb: true) { vertex in
            if !invoked {
                invoked = true
                innerDraws = paint(inner, nested, opacity: 0.65, srgb: false, at: at)
            }
            return shift(vertex)
        }
        #expect(invoked && !innerDraws.isEmpty && !outerDraws.isEmpty)
        #expect(equalBytes(outerDraws, paint(outer, main, opacity: 1, srgb: true, at: shift)))
        #expect(equalBytes(innerDraws, paint(inner, nested, opacity: 0.65, srgb: false, at: at)))
        let singleEars = inner.1.flatMap { triangle in
            paint((inner.0, [triangle]), nested, opacity: 0.65, srgb: false, at: at)
        }
        #expect(equalBytes(singleEars, innerDraws))
    }

    @Test("Large meshes release temporary storage and scratch is reusable after errors")
    func trimAfterPaint() {
        let n = ShapeGradientScratch.maxPoints + 952
        let vertices: [Vec2] = (0..<n).map {
            let angle = Float(2 * Double.pi) * (Float($0) / Float(n))
            return Vec2(150 + 30 * cosf(angle), 100 + 20 * sinf(angle))
        }
        let triangles: [Triangle] = (1..<(n - 1)).map { i in
            ([0, i, i + 1], i == 1 ? 3 : (i + 2 == n ? 6 : 2))
        }
        let p = Vec2(90, 60), q = Vec2(210, 140)
        let gradient = ShapeGradient.linear(p, q, many(4))
        let at: (Vec2) -> Point = { Point($0.x, $0.y) }
        let mesh = (vertices, triangles)
        let actual = paint(mesh, gradient, opacity: 1, srgb: true, at: at)
        #expect(!actual.isEmpty)
        let expected = linearReference(mesh, points: vertices.map(at), starts: at(p), ends: at(q),
                                       stops: premultiplied(gradient, 1, true))
        #expect(equalBytes(actual, expected))
        enum EarlyExit: Error { case cancelled }
        do {
            try ShapeGradientScratch.withScratch { scratch in
                #expect(scratch.points.capacity <= ShapeGradientScratch.maxPoints)
                #expect(scratch.projections.capacity <= ShapeGradientScratch.maxPoints)
                scratch.rawSteps.reserveCapacity(256)
                scratch.cuts.reserveCapacity(1024)
                scratch.bands.reserveCapacity(1024)
                throw EarlyExit.cancelled
            }
        } catch { /* The next borrow verifies cleanup. */ }
        ShapeGradientScratch.withScratch { scratch in
            #expect(scratch.points.isEmpty && scratch.projections.isEmpty)
            #expect(scratch.rawSteps.isEmpty && scratch.rawSteps.capacity <= ShapeGradientScratch.maxSteps)
            #expect(scratch.cuts.isEmpty && scratch.cuts.capacity <= ShapeGradientScratch.maxCuts)
            #expect(scratch.bands.isEmpty && scratch.bands.capacity <= ShapeGradientScratch.maxBands)
        }
    }
}
