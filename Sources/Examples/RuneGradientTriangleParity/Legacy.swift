// crates/rune/examples/gradient_triangle_parity/legacy.rs
// Independent replay of the legacy cuts. A change in production geometry must
// show up as a count or pixel mismatch before a candidate can be accepted.
import Foundation
import Rune
import RuneMotion

typealias Point2 = SIMD2<Float>
typealias RGBA = SIMD4<Float>

func area2(_ a: Point2, _ b: Point2, _ c: Point2) -> Float {
    (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
}

func dot(_ a: Point2, _ b: Point2) -> Float { a.x * b.x + a.y * b.y }

func coincident(_ a: Point2, _ b: Point2) -> Bool {
    abs(a.x - b.x) <= 1e-5 && abs(a.y - b.y) <= 1e-5
}

struct ClipVertex {
    let p: Point2
    let t: Float
    let aa: Bool

    func intersection(_ other: Self, at cut: Float) -> Point2 {
        let (lo, hi) = t <= other.t ? (self, other) : (other, self)
        let span = hi.t - lo.t
        let u = abs(span) <= 1e-12 ? 0 : min(1, max(0, (cut - lo.t) / span))
        return lo.p + (hi.p - lo.p) * u
    }

    @discardableResult
    static func clip(_ points: [Self], into out: inout [Self], at cut: Float, above: Bool) -> Bool {
        out.removeAll(keepingCapacity: true)
        guard points.count >= 3 else { return true }
        func inside(_ t: Float) -> Bool { above ? t >= cut : t <= cut }
        for i in points.indices {
            let a = points[i], b = points[(i + 1) % points.count]
            let keep = inside(a.t)
            if keep { out.append(a) }
            if keep != inside(b.t) {
                out.append(Self(p: a.intersection(b, at: cut), t: cut, aa: !keep && a.aa))
            }
        }
        let n = out.count
        var write = 0
        for i in 0..<n where !coincident(out[i].p, out[(i + 1) % n].p) {
            out[write] = out[i]
            write += 1
        }
        out.removeLast(n - write)
        return write == n
    }
}

struct Ramp {
    typealias Stop = (t: Float, color: RGBA)
    let start: Point2
    let axis: Point2
    let lengthSquared: Float
    let length: Float
    let stops: [Stop]
    let cuts: [Float]
    var bands: Int { cuts.count - 1 }

    init(_ start: Point2, _ end: Point2, _ stops: [Stop]) {
        self.start = start
        axis = end - start
        lengthSquared = dot(axis, axis)
        length = lengthSquared.squareRoot()
        self.stops = stops
        cuts = Self.linearCuts(stops, span: length)
    }

    static func endpoints(_ kind: ShapeGradientKind, points: [Point2],
                          at: (Vec2) -> Point2) -> (Point2, Point2)? {
        switch kind {
        case let .linear(start, end):
            return (at(start), at(end))
        case let .linearAngle(angle):
            var lo = Point2(repeating: .infinity), hi = Point2(repeating: -.infinity)
            for p in points where p.x.isFinite && p.y.isFinite {
                lo = Point2(min(lo.x, p.x), min(lo.y, p.y))
                hi = Point2(max(hi.x, p.x), max(hi.y, p.y))
            }
            guard lo.x.isFinite else { return nil }
            let center = (lo + hi) * 0.5, size = hi - lo
            let d = Point2(sin(angle), -cos(angle))
            let delta = d * ((abs(d.x) * size.x + abs(d.y) * size.y) * 0.5)
            return (center - delta, center + delta)
        case .radial: return nil
        }
    }

    static func difference(_ a: RGBA, _ b: RGBA) -> Float {
        max(abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z), abs(a.w - b.w))
    }

    static func linearCuts(_ stops: [Stop], span: Float) -> [Float] {
        guard let first = stops.first, let last = stops.last else { return [] }
        let pairs = zip(stops, stops.dropFirst())
        let steps = pairs.map { a, b -> Int in
            let dt = b.t - a.t
            guard dt > 1e-6 else { return 0 }
            let diff = difference(a.color, b.color)
            guard diff > 1e-4 else { return 1 }
            return Int(max(1, min(256, ceil(diff * 96), ceil(dt * span / 2))))
        }
        let scale = 256 / Float(max(256, steps.reduce(0, +)))
        var result = [first.t]
        for ((a, b), count) in zip(pairs, steps) where count > 0 {
            let n = max(1, Int((Float(count) * scale).rounded()))
            for j in 1...n {
                let value = a.t + (b.t - a.t) * (Float(j) / Float(n))
                if value > result.last! + 1e-6 { result.append(value) }
            }
        }
        if last.t > result.last! + 1e-6 { result.append(last.t) }
        return result
    }

    func sample(_ t: Float) -> RGBA {
        guard let first = stops.first, let last = stops.last else { return .zero }
        if t <= first.t { return first.color }
        if t >= last.t { return last.color }
        for (a, b) in zip(stops, stops.dropFirst()) where t < b.t || (t <= b.t && b.t > a.t + 1e-6) {
            let u = b.t <= a.t + 1e-6 ? 1 : max(0, min(1, (t - a.t) / (b.t - a.t)))
            return a.color + (b.color - a.color) * u
        }
        return last.color
    }

    func overlapping(_ minT: Float, _ maxT: Float) -> Range<Int> {
        var start = 0
        while start < bands && cuts[start + 1] <= minT { start += 1 }
        var end = start
        while end < bands && cuts[end] < maxT { end += 1 }
        return start..<end
    }
}

struct Ear {
    let vertices: [ClipVertex]
    let mask: UInt32
    var a: Point2 { vertices[0].p }
    var b: Point2 { vertices[1].p }
    var c: Point2 { vertices[2].p }
    var minT: Float { min(vertices[0].t, vertices[1].t, vertices[2].t) }
    var maxT: Float { max(vertices[0].t, vertices[1].t, vertices[2].t) }

    init(points: [Point2], indices: [Int], mask: UInt32, values: [Float]) {
        self.mask = mask
        vertices = indices.enumerated().map { i, j in
            ClipVertex(p: points[j], t: values[j], aa: mask & (1 << i) != 0)
        }
    }
}

struct TriangleStream {
    var instances: [RenderInstance] = []
    let clip: RGBA
    let fade: SIMD4<UInt32>

    mutating func triangle(_ a: Point2, _ b: Point2, _ c: Point2, _ flags: Float, _ fill: RGBA,
                           border: RGBA = .zero, start: Point2 = .zero, axis: Point2 = Point2(0, 1)) {
        let area = area2(a, b, c)
        guard (flags >= 8 || fill.w > 0.0005), area.isFinite, abs(area) >= 1e-4 else { return }
        let x = min(a.x, b.x, c.x), y = min(a.y, b.y, c.y)
        instances.append(RenderInstance(
            rect: RGBA(x, y, max(a.x, b.x, c.x) - x, max(a.y, b.y, c.y) - y),
            radii: RGBA(a.x, a.y, b.x, b.y), fill: fill, border: border,
            params: RGBA(flags, KIND_TRIANGLE, axis.x, axis.y), uv: RGBA(c.x, c.y, start.x, start.y),
            clip: clip, fade: fade))
    }

    mutating func fan(_ poly: [ClipVertex], _ fill: RGBA) {
        guard poly.count >= 3 && fill.w > 0.0005 else { return }
        let last = poly.count - 1
        for j in 1..<last {
            var mask: UInt32 = j == 1 && poly[0].aa ? 1 : 0
            if poly[j].aa { mask |= 2 }
            if j + 1 == last && poly[last].aa { mask |= 4 }
            triangle(poly[0].p, poly[j].p, poly[j + 1].p, Float(mask), fill)
        }
    }

    mutating func legacy(_ ear: Ear, _ ramp: Ramp) {
        let low = ear.minT, high = ear.maxT, cuts = ramp.cuts
        let first = cuts[0], last = cuts[ramp.bands]
        let c0 = ramp.stops[0].color, c1 = ramp.stops.last!.color
        if high <= first || low >= last {
            triangle(ear.a, ear.b, ear.c, Float(ear.mask), high <= first ? c0 : c1)
            return
        }
        let clean = !coincident(ear.a, ear.b) && !coincident(ear.b, ear.c) && !coincident(ear.c, ear.a)
        var a: [ClipVertex] = [], b: [ClipVertex] = []
        if low < first && c0.w > 0.0005 {
            ClipVertex.clip(ear.vertices, into: &a, at: first, above: false)
            fan(a, c0)
        }
        for k in ramp.overlapping(low, high) {
            let lo = cuts[k], hi = cuts[k + 1]
            let fill = ramp.sample((lo + hi) * 0.5)
            guard fill.w > 0.0005 else { continue }
            if low >= lo && clean {
                if high <= hi {
                    triangle(ear.a, ear.b, ear.c, Float(ear.mask), fill)
                    break
                }
                ClipVertex.clip(ear.vertices, into: &b, at: hi, above: false)
            } else {
                let loClean = ClipVertex.clip(ear.vertices, into: &a, at: lo, above: true)
                if a.count < 3 { continue }
                if high <= hi && loClean {
                    fan(a, fill)
                    break
                }
                ClipVertex.clip(a, into: &b, at: hi, above: false)
            }
            fan(b, fill)
        }
        if high > last && c1.w > 0.0005 {
            ClipVertex.clip(ear.vertices, into: &a, at: last, above: true)
            fan(a, c1)
        }
    }
}
