// crates/rune/examples/gradient_triangle_parity/pack.rs
import Rune
import RuneMotion

enum EmitMode: String, CaseIterable {
    case gated = "GatedHybrid"
    case ungated = "UngatedAll"
    case continuous = "ContinuousControl"
}

struct EmitStats {
    var eligible = 0
    var solid = 0
    var fallback = 0
    var legacyEligible = 0
    var legacy = 0
    var fallbackTriangles = 0
    var rejects: [Rejection: Int] = [:]
    var total: Int { eligible + solid + fallback }

    mutating func reject(_ reason: Rejection, count: Int = 1) {
        fallback += count
        rejects[reason, default: 0] += count
    }

    var reasons: String {
        let names = Rejection.allCases.compactMap { reason in
            rejects[reason].map { "\(reason.rawValue)=\($0)" }
        }
        return names.isEmpty ? "none" : names.joined(separator: ", ")
    }
}

private enum Plan {
    case skip, solid(RGBA), eligible(clamp: Bool), fallback(Rejection)
}

private struct Edge: Hashable {
    let i: Int
    let j: Int

    init(_ a: Int, _ b: Int) { i = min(a, b); j = max(a, b) }
}

struct Packing {
    var stream: TriangleStream
    let mode: EmitMode
    var stats = EmitStats()

    /// params.x is an exact integer in Float32. Preserve the low three
    /// boundary flags so a solid fallback needs no separate draw.
    static func flags(mask: UInt32, bands: Int, clamp: Bool, continuous: Bool) -> Float {
        precondition((1...256).contains(bands))
        var bits = (mask & 7) | 8 | (UInt32(bands) << 6)
        if clamp { bits |= 16 }
        if continuous { bits |= 32 }
        return Float(bits)
    }

    init(_ fixture: Fixture, srgb: Bool, clip: RGBA = NO_CLIP, fade: SIMD4<UInt32> = .zero, mode: EmitMode) {
        self.mode = mode
        stream = TriangleStream(clip: clip, fade: fade)
        for item in fixture.items {
            var origin = Point2(item.origin.x, item.origin.y) * fixture.scale
            if fixture.snap { origin = origin.rounded(.toNearestOrAwayFromZero) }
            func quantize(_ v: Float) -> Float {
                fixture.snap && abs(v) < 131_072 ? (v * 64).rounded() / 64 + 0 : v
            }
            for op in item.shape.ops {
                guard case let .fillGradient(points, gradient) = op, points.count >= 3, !gradient.isEmpty else { continue }
                let tris = Shape.triangulate(points)
                guard !tris.isEmpty else { continue }
                let stops = gradient.stops.map {
                    Ramp.Stop($0.offset, srgb ? $0.color.premulSRGB() : $0.color.premul())
                }
                guard stops.contains(where: { $0.color.w > 0.0005 }) else { continue }
                func at(_ p: Vec2) -> Point2 {
                    origin + Point2(quantize(p.x * fixture.scale), quantize(p.y * fixture.scale))
                }
                let px = points.map(at)
                if zip(stops, stops.dropFirst()).allSatisfy({ Ramp.difference($0.color, $1.color) <= 1e-4 }) {
                    solid(tris, points: px, color: stops[0].color, fallback: false)
                    continue
                }
                guard let (start, end) = Ramp.endpoints(gradient.kind, points: px, at: at) else {
                    stats.reject(.notLinear, count: tris.count)
                    continue
                }
                let ramp = Ramp(start, end, stops)
                guard ramp.lengthSquared.isFinite, ramp.lengthSquared > 1e-8, start.x.isFinite, start.y.isFinite else {
                    solid(tris, points: px, color: stops.last!.color, fallback: true)
                    continue
                }
                emit(tris, points: px, ramp: ramp)
            }
        }
    }

    private mutating func solid(_ tris: [([Int], UInt8)], points: [Point2], color: RGBA, fallback: Bool) {
        let start = stream.instances.count
        for (indices, mask) in tris {
            stream.triangle(points[indices[0]], points[indices[1]], points[indices[2]], Float(mask), color)
        }
        let added = stream.instances.count - start
        stats.legacy += added
        if fallback {
            stats.reject(.degenerateAxis, count: tris.count)
            stats.fallbackTriangles += added
        } else {
            stats.solid += tris.count
        }
    }

    private func plan(_ ear: Ear, _ ramp: Ramp, twoStops: Bool) -> Plan {
        let area = area2(ear.a, ear.b, ear.c)
        guard area.isFinite, abs(area) >= 1e-4, ear.vertices.allSatisfy({ $0.t.isFinite }) else { return .skip }
        if ear.maxT <= ramp.cuts[0] { return .solid(ramp.stops[0].color) }
        if ear.minT >= ramp.cuts[ramp.bands] { return .solid(ramp.stops.last!.color) }
        guard twoStops else { return .fallback(.stopLayout) }
        if mode == .gated, let reason = ear.rejection(ramp) { return .fallback(reason) }
        return .eligible(clamp: ear.minT < 0 || ear.maxT > 1)
    }

    /// Demotion propagates to adjacent triangles. Splitting a hard edge on
    /// just one side may change ownership of a pixel lying on the edge.
    private func avoidSeams(_ plans: inout [Plan], tris: [([Int], UInt8)], ears: [Ear], ramp: Ramp) {
        let cuts = ramp.cuts.dropFirst().dropLast()
        guard !cuts.isEmpty else { return }
        var changed: Bool
        repeat {
            changed = false
            var fallbackEdges = Set<Edge>()
            for (plan, (indices, mask)) in zip(plans, tris) {
                guard case .fallback = plan else { continue }
                for i in 0..<3 where mask & (1 << i) == 0 {
                    fallbackEdges.insert(Edge(indices[i], indices[(i + 1) % 3]))
                }
            }
            for j in plans.indices {
                guard case .eligible = plans[j] else { continue }
                let ear = ears[j], indices = tris[j].0
                for i in 0..<3 where !ear.vertices[i].aa {
                    let k = (i + 1) % 3
                    guard fallbackEdges.contains(Edge(indices[i], indices[k])) else { continue }
                    let u = ear.vertices[i], v = ear.vertices[k]
                    if cuts.contains(where: { min(u.t, v.t) < $0 && $0 < max(u.t, v.t) }),
                       hitsPixelCenter(u.p, v.p, tolerance: ear.precision(ramp)) {
                        plans[j] = .fallback(.mixedSeam)
                        changed = true
                        break
                    }
                }
            }
        } while changed
    }

    private mutating func emit(_ tris: [([Int], UInt8)], points: [Point2], ramp: Ramp) {
        let inv = 1 / ramp.lengthSquared
        let values = points.map { dot($0 - ramp.start, ramp.axis) * inv }
        let ears = tris.map { Ear(points: points, indices: $0.0, mask: UInt32($0.1), values: values) }
        let stops = ramp.stops
        let twoStops = stops.count == 2 && stops[0].t == 0 && stops[1].t == 1 && (1...256).contains(ramp.bands)
            && stops.allSatisfy { stop in (0..<4).allSatisfy { stop.color[$0].isFinite } }
        var plans = ears.map { plan($0, ramp, twoStops: twoStops) }
        if mode == .gated { avoidSeams(&plans, tris: tris, ears: ears, ramp: ramp) }
        var scratch = TriangleStream(clip: stream.clip, fade: stream.fade)
        for (ear, plan) in zip(ears, plans) {
            let before = stream.instances.count
            switch plan {
            case .skip: continue
            case .solid(let fill):
                stream.triangle(ear.a, ear.b, ear.c, Float(ear.mask), fill)
                stats.solid += 1
            case .fallback(let reason):
                stream.legacy(ear, ramp)
                stats.reject(reason)
                stats.fallbackTriangles += stream.instances.count - before
            case .eligible(let clamp):
                scratch.instances.removeAll(keepingCapacity: true)
                scratch.legacy(ear, ramp)
                stats.eligible += 1
                stats.legacy += scratch.instances.count
                stats.legacyEligible += scratch.instances.count
                let flags = Self.flags(mask: ear.mask, bands: ramp.bands, clamp: clamp, continuous: mode == .continuous)
                stream.triangle(ear.a, ear.b, ear.c, flags, stops[0].color,
                                border: stops[1].color, start: ramp.start, axis: ramp.axis)
                continue
            }
            stats.legacy += stream.instances.count - before
        }
    }
}
