import Foundation
import RuneRef
#if canImport(simd)
import simd
#endif

/// Gradient fill emission for vector shapes: linear strip slicing, radial polar-ring clipping, and
/// the analytic `KIND_RADIAL` fast path for axis-aligned `Shape.Op.rectGradient`
/// (upstream `crates/rune/src/runtime/paint/shape/gradient.rs`, `8fd139591`).
///
/// The geometry is renderer-neutral: every slice is reported through an `emit` callback as a
/// device-pixel triangle with a 3-bit antialiased-edge mask and a premultiplied fill, which the
/// production painter turns into `KIND_TRIANGLE` `RenderInstance`s and the reference painter into
/// RuneRef `Primitive.triangle`s.
enum ShapeGradientPaint {
    /// `(a, b, c, aaMask, premultipliedFill)` for one triangle in device pixels.
    typealias Emit = (SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, UInt32, SIMD4<Float>) -> Void
    typealias Triangle = ShapeTriangulate.Triangle
    typealias PremulStops = GradientBuffer<(Float, SIMD4<Float>)>
    typealias ClipPoly = GradientBuffer<ClipVert>

    static let maxLinearCuts = 256
    static let maxRadialRings = 40
    static let minRadialSectors = 16
    static let maxRadialSectors = 40
    static let areaEps: Float = 1e-4

    struct ClipVert {
        var p: SIMD2<Float>
        var t: Float
        var edgeAA: Bool
    }

    private struct PolyVert {
        var p: SIMD2<Float>
        var edgeAA: Bool
    }

    // MARK: Colour

    @inline(__always)
    static func premul(_ c: Color, opacity: Float, srgb: Bool) -> SIMD4<Float> {
        let v = c.simd4(srgb: srgb)
        let a = min(max(v.w * opacity, 0), 1)
        return SIMD4<Float>(v.x * a, v.y * a, v.z * a, a)
    }

    /// Premultiplies every gradient stop once for this paint opacity and blending space (`premul_stops`).
    static func premulStops(_ gradient: ShapeGradient, opacity: Float, srgb: Bool) -> PremulStops {
        var result = PremulStops(repeating: (0, .zero), capacity: gradient.stops.count)
        for stop in gradient.stops {
            result.append((stop.offset, premul(stop.color, opacity: opacity, srgb: srgb)))
        }
        return result
    }

    @inline(__always)
    static func maxChannelDiff(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> Float {
        let d = a - b
        return max(max(abs(d.x), abs(d.y)), max(abs(d.z), abs(d.w)))
    }

    static func samplePremul(_ stops: PremulStops, _ t: Float) -> SIMD4<Float> {
        guard let first = stops.first, let last = stops.last else { return .zero }
        if t <= first.0 { return first.1 }
        if t >= last.0 { return last.1 }
        for i in 0..<(stops.count - 1) {
            let (t0, c0) = stops[i]
            let (t1, c1) = stops[i + 1]
            if t < t1 || (t <= t1 && t1 > t0 + 1e-6) {
                let u: Float = t1 <= t0 + 1e-6 ? 1 : min(max((t - t0) / (t1 - t0), 0), 1)
                return c0 + (c1 - c0) * u
            }
        }
        return last.1
    }

    // MARK: Emission helpers

    /// Skips invisible or degenerate triangles before emitting (`emit_tri`).
    @inline(__always)
    private static func tri(
        _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>, _ aa: UInt32, _ fill: SIMD4<Float>, _ emit: Emit
    ) {
        if fill.w <= 0.0005 { return }
        let area2 = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        if !area2.isFinite || abs(area2) < areaEps { return }
        emit(a, b, c, aa, fill)
    }

    private static func solidMesh(_ ptsPx: [SIMD2<Float>], _ tris: [Triangle], _ fill: SIMD4<Float>, _ emit: Emit) {
        if fill.w <= 0.0005 { return }
        for t in tris {
            tri(ptsPx[t.indices[0]], ptsPx[t.indices[1]], ptsPx[t.indices[2]], UInt32(t.aaMask), fill, emit)
        }
    }

    // MARK: Analytic rect fast path

    /// One `KIND_RADIAL` stop span: `fill`/`border` are the span's premultiplied end colours and
    /// `params`/`uv` the instance lanes.
    struct RectSpan {
        var fill: SIMD4<Float>
        var border: SIMD4<Float>
        var params: SIMD4<Float>
        var uv: SIMD4<Float>
    }

    /// The analytic `KIND_RADIAL` spans for an unrotated `rectGradient` at `rectPx = [x0, y0, w, h]`,
    /// returning false if the caller should triangulate and slice instead.
    /// Stream stop pairs directly into the frame to avoid an intermediate array.
    static func rectSpans(
        rectPx: SIMD4<Float>,
        origin: SIMD2<Float>,
        k: SIMD2<Float>,
        gradient: ShapeGradient,
        opacity: Float,
        srgb: Bool,
        emit: (RectSpan) -> Void
    ) -> Bool {
        let (x0, y0, bw, bh) = (rectPx.x, rectPx.y, rectPx.z, rectPx.w)
        let stops = gradient.stops
        if stops.count < 2 { return true }
        let uv: SIMD4<Float>
        switch gradient.kind {
        case let .linearAngle(angle):
            let (dx, dy) = (sinf(angle), -cosf(angle))
            let span = max(abs(dx) * bw + abs(dy) * bh, 1e-3)
            uv = SIMD4<Float>(dx / span, dy / span, 0, 0)
        case let .radial(center, radius, rotation) where abs(rotation) <= 1e-6:
            let cx = (origin.x + center.x * k.x) - x0
            let cy = (origin.y + center.y * k.y) - y0
            uv = SIMD4<Float>(cx, cy, max(radius.x * k.x, 1e-3), max(radius.y * k.y, 1e-3))
        default:
            return false
        }
        let segs = stops.count - 1
        var previous = premul(stops[0].color, opacity: opacity, srgb: srgb)
        for seg in 0..<segs {
            let t0v = stops[seg].offset
            let t1v = stops[seg + 1].offset
            let c0 = previous
            let c1 = premul(stops[seg + 1].color, opacity: opacity, srgb: srgb)
            previous = c1
            if c0.w <= 0.0005 && c1.w <= 0.0005 { continue }
            let t0 = t0v + (seg > 0 ? 2 : 0)
            let t1 = t1v + (seg + 1 < segs ? 2 : 0)
            emit(RectSpan(fill: c0, border: c1, params: SIMD4<Float>(t0, KIND_RADIAL, 0, t1), uv: uv))
        }
        return true
    }

    // MARK: Triangle meshes

    /// Slices an already-triangulated shape mesh into solid-coloured triangles following `gradient`
    /// (`push_gradient_triangles`). `at` maps shape points to device pixels including any direct
    /// turn; `atUpright` maps without the turn (an angled ramp spans the upright bounding box).
    static func gradientTriangles(
        verts: [Vec2],
        tris: [Triangle],
        at: (Vec2) -> SIMD2<Float>,
        atUpright: (Vec2) -> SIMD2<Float>,
        directTurn: (angle: Float, pivot: SIMD2<Float>)?,
        gradient: ShapeGradient,
        opacity: Float,
        srgb: Bool,
        emit: Emit
    ) {
        if tris.isEmpty || verts.isEmpty || gradient.isEmpty { return }
        let stops = premulStops(gradient, opacity: opacity, srgb: srgb)
        if stops.allSatisfy({ $0.1.w <= 0.0005 }) { return }
        ShapeGradientScratch.withScratch { scratch in
            scratch.points.reserveCapacity(verts.count)
            for vertex in verts { scratch.points.append(at(vertex)) }
            let ptsPx = scratch.points
            var uniform = true
            for i in 0..<max(0, stops.count - 1) where maxChannelDiff(stops[i].1, stops[i + 1].1) > 1e-4 {
                uniform = false
                break
            }
            if uniform {
                solidMesh(ptsPx, tris, stops[0].1, emit)
                return
            }
            switch gradient.kind {
            case let .linear(start, end):
                pushLinear(scratch, tris, at(start), at(end), stops, emit)
            case let .linearAngle(angle):
                var (x0, y0, x1, y1) = (Float.infinity, Float.infinity, -Float.infinity, -Float.infinity)
                for v in verts {
                    let p = atUpright(v)
                    if p.x.isFinite && p.y.isFinite {
                        x0 = min(x0, p.x); y0 = min(y0, p.y)
                        x1 = max(x1, p.x); y1 = max(y1, p.y)
                    }
                }
                if !x0.isFinite { return }
                let (bw, bh) = (max(x1 - x0, 0), max(y1 - y0, 0))
                let (cx, cy) = ((x0 + x1) * 0.5, (y0 + y1) * 0.5)
                let (dx, dy) = (sinf(angle), -cosf(angle))
                let halfSpan = (abs(dx) * bw + abs(dy) * bh) * 0.5
                var p0 = SIMD2<Float>(cx - dx * halfSpan, cy - dy * halfSpan)
                var p1 = SIMD2<Float>(cx + dx * halfSpan, cy + dy * halfSpan)
                if let (turnAngle, pivot) = directTurn {
                    let (ts, tc) = (sinf(turnAngle), cosf(turnAngle))
                    p0 = rotPx(p0, pivot, ts, tc)
                    p1 = rotPx(p1, pivot, ts, tc)
                }
                pushLinear(scratch, tris, p0, p1, stops, emit)
            case let .radial(center, radius, rotation):
                let (rs, rc) = (sinf(rotation), cosf(rotation))
                let centerPx = at(center)
                let uEnd = at(Vec2(center.x + radius.x * rc, center.y + radius.x * rs))
                let vEnd = at(Vec2(center.x - radius.y * rs, center.y + radius.y * rc))
                pushRadial(scratch, tris, centerPx, uEnd - centerPx, vEnd - centerPx, stops, emit)
            }
        }
    }

    @inline(__always)
    static func rotPx(_ p: SIMD2<Float>, _ pivot: SIMD2<Float>, _ sin: Float, _ cos: Float) -> SIMD2<Float> {
        let (dx, dy) = (p.x - pivot.x, p.y - pivot.y)
        return SIMD2<Float>(pivot.x + cos * dx - sin * dy, pivot.y + sin * dx + cos * dy)
    }

    /// Band boundaries along `t` for `stops`, bounded by colour resolution and pixel span (`build_cuts`).
    private static func buildCuts(
        _ stops: PremulStops, spanPx: Float, maxCuts: Int, minBandPx: Float, colorRes: Float,
        rawSteps: inout [Int], cuts: inout [Float]
    ) {
        rawSteps.removeAll(keepingCapacity: true)
        rawSteps.reserveCapacity(stops.count - 1)
        var totalSteps = 0
        for i in 0..<max(0, stops.count - 1) {
            let (t0, c0) = stops[i]
            let (t1, c1) = stops[i + 1]
            let dt = t1 - t0
            if dt <= 1e-6 {
                rawSteps.append(0)
                continue
            }
            let diff = maxChannelDiff(c0, c1)
            let steps: Int
            if diff <= 1e-4 {
                steps = 1
            } else {
                let byColor = ceilf(diff * colorRes)
                let byPx = ceilf((dt * spanPx) / minBandPx)
                steps = Int(min(Float(maxCuts), max(1, min(byColor, byPx))))
            }
            totalSteps += steps
            rawSteps.append(steps)
        }
        let scale: Float = totalSteps > maxCuts ? Float(maxCuts) / Float(totalSteps) : 1
        cuts.removeAll(keepingCapacity: true)
        cuts.reserveCapacity(min(totalSteps, maxCuts) + stops.count + 2)
        cuts.append(stops[0].0)
        for i in 0..<rawSteps.count {
            let (t0, t1) = (stops[i].0, stops[i + 1].0)
            let steps = rawSteps[i]
            if steps == 0 { continue }
            let n = max(Int((Float(steps) * scale).rounded()), 1)
            for j in 1...n {
                let v = t0 + (t1 - t0) * (Float(j) / Float(n))
                if let prev = cuts.last, !(v > prev + 1e-6) { continue }
                cuts.append(v)
            }
        }
        let lastT = stops[stops.count - 1].0
        if let prev = cuts.last, lastT > prev + 1e-6 { cuts.append(lastT) }
    }

    @inline(__always)
    private static func coincident(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Bool {
        abs(a.x - b.x) <= 1e-5 && abs(a.y - b.y) <= 1e-5
    }

    /// Canonical interpolation along edge `a..b` at `t = cut`, always oriented `lo.t < hi.t` so both
    /// sides of a shared cut line compute bit-identical vertices (`lerp_t_edge`).
    @inline(__always)
    private static func lerpTEdge(_ a: ClipVert, _ b: ClipVert, _ cut: Float) -> SIMD2<Float> {
        let (lo, hi) = a.t <= b.t ? (a, b) : (b, a)
        let denom = hi.t - lo.t
        let u: Float = abs(denom) <= 1e-12 ? 0 : min(max((cut - lo.t) / denom, 0), 1)
        return SIMD2<Float>(lo.p.x + (hi.p.x - lo.p.x) * u, lo.p.y + (hi.p.y - lo.p.y) * u)
    }

    /// True if clipping needed no subsequent coincident-edge cleanup.
    @discardableResult
    static func clipPolyT(_ input: ClipPoly, _ out: inout ClipPoly, _ cut: Float, keepGE: Bool) -> Bool {
        out.truncate(0)
        let n = input.count
        if n < 3 { return true }
        var cur = input[0]
        var inCur = keepGE ? cur.t >= cut : cur.t <= cut
        for i in 0..<n {
            let nxt = input[i + 1 == n ? 0 : i + 1]
            let inNxt = keepGE ? nxt.t >= cut : nxt.t <= cut
            switch (inCur, inNxt) {
            case (true, true):
                out.append(cur)
            case (true, false):
                out.append(cur)
                out.append(ClipVert(p: lerpTEdge(cur, nxt, cut), t: cut, edgeAA: false))
            case (false, true):
                out.append(ClipVert(p: lerpTEdge(cur, nxt, cut), t: cut, edgeAA: cur.edgeAA))
            case (false, false):
                break
            }
            cur = nxt
            inCur = inNxt
        }
        // Remove consecutive coincident vertices, dropping the predecessor so the survivor keeps
        // the outgoing edge's AA flag.
        let len = out.count
        var write = 0
        for read in 0..<len {
            let next = out[(read + 1) % len]
            let cur = out[read]
            if coincident(cur.p, next.p) { continue }
            out[write] = cur
            write += 1
        }
        out.truncate(write)
        return write == len
    }

    private static func clipFan(_ poly: ClipPoly, _ fill: SIMD4<Float>, _ emit: Emit) {
        if poly.count < 3 || fill.w <= 0.0005 { return }
        let last = poly.count - 1
        for j in 1..<last {
            let aa = UInt32(j == 1 && poly[0].edgeAA ? 1 : 0)
                | (UInt32(poly[j].edgeAA ? 1 : 0) << 1)
                | (UInt32(j + 1 == last && poly[last].edgeAA ? 1 : 0) << 2)
            tri(poly[0].p, poly[j].p, poly[j + 1].p, aa, fill, emit)
        }
    }

    private static func pushLinear(
        _ scratch: ShapeGradientScratch, _ tris: [Triangle], _ p0: SIMD2<Float>, _ p1: SIMD2<Float>,
        _ stops: PremulStops, _ emit: Emit
    ) {
        let ptsPx = scratch.points
        let axis = p1 - p0
        let lenSq = axis.x * axis.x + axis.y * axis.y
        if !lenSq.isFinite || lenSq <= 1e-8 {
            solidMesh(ptsPx, tris, stops[stops.count - 1].1, emit)
            return
        }
        let lenPx = lenSq.squareRoot()
        let invLenSq = 1 / lenSq
        scratch.projections.reserveCapacity(ptsPx.count)
        for p in ptsPx {
            scratch.projections.append(((p.x - p0.x) * axis.x + (p.y - p0.y) * axis.y) * invLenSq)
        }
        buildCuts(stops, spanPx: lenPx, maxCuts: maxLinearCuts, minBandPx: 2, colorRes: 96,
                  rawSteps: &scratch.rawSteps, cuts: &scratch.cuts)
        let tVals = scratch.projections
        let cuts = scratch.cuts
        let tFirst = cuts[0]
        let tLast = cuts[cuts.count - 1]
        let firstFill = stops[0].1
        let lastFill = stops[stops.count - 1].1
        let bandCount = cuts.count - 1
        let cacheCount = tris.count > 1 ? min(bandCount, ShapeGradientScratch.maxBands) : 0
        let seed = ClipVert(p: .zero, t: 0, edgeAA: false)
        var base = ClipPoly(repeating: seed)
        var bufA = ClipPoly(repeating: seed)
        var bufB = ClipPoly(repeating: seed)

        for t in tris {
            let (ia, ib, ic) = (t.indices[0], t.indices[1], t.indices[2])
            let aa = UInt32(t.aaMask)
            let (a, b, c) = (ptsPx[ia], ptsPx[ib], ptsPx[ic])
            let (ta, tb, tc) = (tVals[ia], tVals[ib], tVals[ic])
            if !ta.isFinite || !tb.isFinite || !tc.isFinite { continue }
            let tMin = min(ta, min(tb, tc))
            let tMax = max(ta, max(tb, tc))
            if tMax <= tFirst {
                tri(a, b, c, aa, firstFill, emit)
                continue
            }
            if tMin >= tLast {
                tri(a, b, c, aa, lastFill, emit)
                continue
            }
            base.truncate(0)
            base.append(ClipVert(p: a, t: ta, edgeAA: aa & 1 != 0))
            base.append(ClipVert(p: b, t: tb, edgeAA: aa & 2 != 0))
            base.append(ClipVert(p: c, t: tc, edgeAA: aa & 4 != 0))
            let clean = !coincident(a, b) && !coincident(b, c) && !coincident(c, a)
            if tMin < tFirst && firstFill.w > 0.0005 {
                clipPolyT(base, &bufA, tFirst, keepGE: false)
                clipFan(bufA, firstFill, emit)
            }
            if cacheCount > 0 && scratch.bands.isEmpty {
                scratch.bands.reserveCapacity(cacheCount)
                scratch.bands.append(contentsOf: repeatElement(nil, count: cacheCount))
            }
            var low = 0, high = cuts.count
            while low < high {
                let mid = low + (high - low) / 2
                if cuts[mid] <= tMin { low = mid + 1 } else { high = mid }
            }
            for k in max(low - 1, 0)..<bandCount {
                let lo = cuts[k], hi = cuts[k + 1]
                if lo >= tMax { break }
                if hi <= tMin { continue }
                let fill: SIMD4<Float>
                if k < cacheCount, let cached = scratch.bands[k] {
                    fill = cached
                } else {
                    fill = samplePremul(stops, (lo + hi) * 0.5)
                    if k < cacheCount { scratch.bands[k] = fill }
                }
                if fill.w <= 0.0005 { continue }
                // A half-plane wholly containing this clean polygon is a
                // no-op. Dirty inputs must still remove coincident edges.
                let withinHi = tMax <= hi && lo <= hi
                if tMin >= lo && clean {
                    if withinHi {
                        tri(a, b, c, aa & 7, fill, emit)
                        break
                    }
                    clipPolyT(base, &bufB, hi, keepGE: false)
                } else {
                    let cleanLo = clipPolyT(base, &bufA, lo, keepGE: true)
                    if bufA.count < 3 {
                        if withinHi { break }
                        continue
                    }
                    if withinHi && cleanLo {
                        clipFan(bufA, fill, emit)
                        break
                    }
                    clipPolyT(bufA, &bufB, hi, keepGE: false)
                }
                clipFan(bufB, fill, emit)
            }
            if tMax > tLast && lastFill.w > 0.0005 {
                clipPolyT(base, &bufA, tLast, keepGE: true)
                clipFan(bufA, lastFill, emit)
            }
        }
    }

    /// Clips convex `input` against the directed half-plane `u -> v` (interior on the left in CCW
    /// orientation), canonicalizing endpoint order so triangles sharing an edge compute
    /// bit-identical intersections (`clip_poly_halfplane`).
    private static func clipPolyHalfplane(
        _ input: [PolyVert], _ out: inout [PolyVert], _ u: SIMD2<Float>, _ v: SIMD2<Float>, _ edgeAA: Bool
    ) {
        out.removeAll(keepingCapacity: true)
        let n = input.count
        if n < 3 { return }
        let swap = u.x > v.x || (u.x == v.x && u.y > v.y)
        let (lo, hi) = swap ? (v, u) : (u, v)
        let e = hi - lo
        func signed(_ p: SIMD2<Float>) -> Float { e.x * (p.y - lo.y) - e.y * (p.x - lo.x) }
        func inside(_ d: Float) -> Bool { swap ? d <= 0 : d >= 0 }
        func intersect(_ p0: SIMD2<Float>, _ d0: Float, _ p1: SIMD2<Float>, _ d1: Float) -> SIMD2<Float> {
            let (a, da, b, db) = d0 <= d1 ? (p0, d0, p1, d1) : (p1, d1, p0, d0)
            let denom = db - da
            let t: Float = abs(denom) <= 1e-12 ? 0 : min(max(-da / denom, 0), 1)
            return SIMD2<Float>(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)
        }
        for i in 0..<n {
            let cur = input[i]
            let nxt = input[(i + 1) % n]
            let dCur = signed(cur.p)
            let dNxt = signed(nxt.p)
            switch (inside(dCur), inside(dNxt)) {
            case (true, true):
                out.append(cur)
            case (true, false):
                out.append(cur)
                out.append(PolyVert(p: intersect(cur.p, dCur, nxt.p, dNxt), edgeAA: edgeAA))
            case (false, true):
                out.append(PolyVert(p: intersect(cur.p, dCur, nxt.p, dNxt), edgeAA: cur.edgeAA))
            case (false, false):
                break
            }
        }
        let len = out.count
        var write = 0
        for read in 0..<len {
            let next = out[(read + 1) % len]
            let cur = out[read]
            if coincident(cur.p, next.p) { continue }
            out[write] = cur
            write += 1
        }
        out.removeLast(len - write)
    }

    /// Minimum distance from the origin to triangle `(a, b, c)` (`origin_dist_to_tri`).
    static func originDistToTri(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) -> Float {
        func cross(_ u: SIMD2<Float>, _ v: SIMD2<Float>) -> Float { u.x * v.y - u.y * v.x }
        let c0 = cross(a, b), c1 = cross(b, c), c2 = cross(c, a)
        if (c0 >= 0 && c1 >= 0 && c2 >= 0) || (c0 <= 0 && c1 <= 0 && c2 <= 0) { return 0 }
        func segDist(_ p: SIMD2<Float>, _ q: SIMD2<Float>) -> Float {
            let d = q - p
            let l2 = d.x * d.x + d.y * d.y
            if l2 <= 1e-12 { return hypotf(p.x, p.y) }
            let t = min(max(-(p.x * d.x + p.y * d.y) / l2, 0), 1)
            return hypotf(p.x + d.x * t, p.y + d.y * t)
        }
        return min(segDist(a, b), min(segDist(b, c), segDist(c, a)))
    }

    private static func pushRadial(
        _ scratch: ShapeGradientScratch, _ tris: [Triangle], _ centerPx: SIMD2<Float>, _ uPx: SIMD2<Float>, _ vPx: SIMD2<Float>,
        _ stops: PremulStops, _ emit: Emit
    ) {
        let ptsPx = scratch.points
        let det = uPx.x * vPx.y - uPx.y * vPx.x
        if !det.isFinite || abs(det) <= 1e-6 {
            solidMesh(ptsPx, tris, stops[stops.count - 1].1, emit)
            return
        }
        let invDet = 1 / det
        let normPts: [SIMD2<Float>] = ptsPx.map { p in
            let dx = p.x - centerPx.x
            let dy = p.y - centerPx.y
            return SIMD2<Float>((vPx.y * dx - vPx.x * dy) * invDet, (-uPx.y * dx + uPx.x * dy) * invDet)
        }
        var maxR: Float = 0
        for q in normPts {
            let r = hypotf(q.x, q.y)
            if r.isFinite { maxR = max(maxR, r) }
        }
        let radiusPx = max(hypotf(uPx.x, uPx.y), hypotf(vPx.x, vPx.y))
        let sectors = Int(min(Float(maxRadialSectors), max(Float(minRadialSectors), ceilf(radiusPx * 0.4))))
        let invCosHalf = 1 / cosf(Float(Double.pi) / Float(sectors))

        buildCuts(stops, spanPx: radiusPx, maxCuts: maxRadialRings, minBandPx: 3, colorRes: 48,
                  rawSteps: &scratch.rawSteps, cuts: &scratch.cuts)
        if scratch.cuts[0] > 1e-6 { scratch.cuts.insert(0, at: 0) }
        let innerEnd = scratch.cuts[scratch.cuts.count - 1]
        if maxR > innerEnd { scratch.cuts.append((maxR * invCosHalf) * 1.02 + 1) }
        let cuts = scratch.cuts

        let dirs: [SIMD2<Float>] = (0..<sectors).map { j in
            let a = Float(2 * Double.pi) * (Float(j) / Float(sectors))
            let (s, c) = (sinf(a), cosf(a))
            return SIMD2<Float>(c * uPx.x + s * vPx.x, c * uPx.y + s * vPx.y)
        }
        func ringPt(_ r: Float, _ j: Int) -> SIMD2<Float> { centerPx + r * dirs[j] }

        let lastFill = stops[stops.count - 1].1
        var bufA: [PolyVert] = []
        var bufB: [PolyVert] = []
        var cell: [PolyVert] = []
        bufA.reserveCapacity(8)
        bufB.reserveCapacity(8)
        cell.reserveCapacity(4)

        for t in tris {
            let (ia, ib, ic) = (t.indices[0], t.indices[1], t.indices[2])
            let aa = UInt32(t.aaMask)
            let a = ptsPx[ia]
            var b = ptsPx[ib]
            var c = ptsPx[ic]
            let (qa, qb, qc) = (normPts[ia], normPts[ib], normPts[ic])
            let area2 = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
            if !area2.isFinite || abs(area2) < areaEps { continue }
            // Orient the triangle CCW in pixel space for consistent half-planes.
            let aaAB: Bool, aaBC: Bool, aaCA: Bool
            if area2 < 0 {
                swap(&b, &c)
                (aaAB, aaBC, aaCA) = (aa & 4 != 0, aa & 2 != 0, aa & 1 != 0)
            } else {
                (aaAB, aaBC, aaCA) = (aa & 1 != 0, aa & 2 != 0, aa & 4 != 0)
            }
            let triRMin = originDistToTri(qa, qb, qc)
            if triRMin >= innerEnd {
                let triAA = UInt32(aaAB ? 1 : 0) | (UInt32(aaBC ? 1 : 0) << 1) | (UInt32(aaCA ? 1 : 0) << 2)
                tri(a, b, c, triAA, lastFill, emit)
                continue
            }
            let triRMax = max(hypotf(qa.x, qa.y), max(hypotf(qb.x, qb.y), hypotf(qc.x, qc.y)))
            let (tx0, ty0) = (min(a.x, min(b.x, c.x)), min(a.y, min(b.y, c.y)))
            let (tx1, ty1) = (max(a.x, max(b.x, c.x)), max(a.y, max(b.y, c.y)))

            for m in 0..<(cuts.count - 1) {
                let rIn = cuts[m]
                let rOut = cuts[m + 1]
                if triRMax < rIn || triRMin > rOut * invCosHalf { continue }
                let fill = rIn >= innerEnd ? lastFill : samplePremul(stops, (rIn + rOut) * 0.5)
                if fill.w <= 0.0005 { continue }
                for j in 0..<sectors {
                    let jn = (j + 1) % sectors
                    cell.removeAll(keepingCapacity: true)
                    if rIn <= 1e-6 {
                        cell.append(PolyVert(p: centerPx, edgeAA: false))
                        cell.append(PolyVert(p: ringPt(rOut, j), edgeAA: false))
                        cell.append(PolyVert(p: ringPt(rOut, jn), edgeAA: false))
                    } else {
                        cell.append(PolyVert(p: ringPt(rIn, j), edgeAA: false))
                        cell.append(PolyVert(p: ringPt(rOut, j), edgeAA: false))
                        cell.append(PolyVert(p: ringPt(rOut, jn), edgeAA: false))
                        cell.append(PolyVert(p: ringPt(rIn, jn), edgeAA: false))
                    }
                    var (cx0, cy0, cx1, cy1) = (Float.infinity, Float.infinity, -Float.infinity, -Float.infinity)
                    for v in cell {
                        cx0 = min(cx0, v.p.x); cy0 = min(cy0, v.p.y)
                        cx1 = max(cx1, v.p.x); cy1 = max(cy1, v.p.y)
                    }
                    if cx1 < tx0 || cx0 > tx1 || cy1 < ty0 || cy0 > ty1 { continue }
                    clipPolyHalfplane(cell, &bufA, a, b, aaAB)
                    if bufA.count < 3 { continue }
                    clipPolyHalfplane(bufA, &bufB, b, c, aaBC)
                    if bufB.count < 3 { continue }
                    clipPolyHalfplane(bufB, &bufA, c, a, aaCA)
                    if bufA.count < 3 { continue }
                    let last = bufA.count - 1
                    for k in 1..<last {
                        let triAA = UInt32(k == 1 && bufA[0].edgeAA ? 1 : 0)
                            | (UInt32(bufA[k].edgeAA ? 1 : 0) << 1)
                            | (UInt32(k + 1 == last && bufA[last].edgeAA ? 1 : 0) << 2)
                        tri(bufA[0].p, bufA[k].p, bufA[k + 1].p, triAA, fill, emit)
                    }
                }
            }
        }
    }
}

// MARK: - Painter adapters

extension ShapeGradientPaint {
    /// The mesh a gradient op fills, in shape coordinates (`rectGradient` flattened to its rounded
    /// polygon), or `nil` for non-gradient ops.
    static func mesh(of op: Shape.Op) -> (verts: [Vec2], tris: [Triangle], gradient: ShapeGradient)? {
        switch op {
        case let .fillGradient(points, gradient):
            return (points, Shape.triangulate(points), gradient)
        case let .fillCompoundGradient(contours, rule, gradient):
            let (verts, tris) = Shape.triangulateCompound(contours, rule: rule)
            return (verts, tris, gradient)
        case let .fillAreaGradient(area, gradient):
            let (verts, tris) = area.triangles()
            return (verts, tris, gradient)
        case let .rectGradient(rect, radii, gradient):
            let pts = Shape.roundedRectPoints(rect, radii: radii)
            return (pts, Shape.triangulate(pts), gradient)
        default:
            return nil
        }
    }

    /// A production `KIND_TRIANGLE` instance for one slice (`emit_tri`).
    @inline(__always)
    static func triangleInstance(
        _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>, aa: UInt32, fill: SIMD4<Float>,
        clip: SIMD4<Float>, fade: SIMD4<UInt32>
    ) -> RenderInstance {
        // f32::min/max prefer the numeric endpoint for an unordered pair
        // and the second endpoint on equal values, including signed zero.
        @inline(__always) func lo(_ x: Float, _ y: Float) -> Float { y.isNaN || x < y ? x : y }
        @inline(__always) func hi(_ x: Float, _ y: Float) -> Float { y.isNaN || x > y ? x : y }
        let (x0, y0) = (lo(lo(a.x, b.x), c.x), lo(lo(a.y, b.y), c.y))
        let (x1, y1) = (hi(hi(a.x, b.x), c.x), hi(hi(a.y, b.y), c.y))
        return RenderInstance(
            rect: SIMD4<Float>(x0, y0, x1 - x0, y1 - y0),
            radii: SIMD4<Float>(a.x, a.y, b.x, b.y),
            fill: fill,
            border: .zero,
            params: SIMD4<Float>(Float(aa), KIND_TRIANGLE, 0, 1),
            uv: SIMD4<Float>(c.x, c.y, 0, 0),
            clip: clip,
            fade: fade
        )
    }

    /// Production-painter arm for the four gradient `Shape.Op`s (`push_shape`'s gradient arms).
    /// Returns `false` (emitting nothing) for any other op.
    ///
    /// - Parameters:
    ///   - at: shape point to device px, including `directTurn`.
    ///   - atUpright: shape point to device px without the turn.
    ///   - rectEdgesPx: resolves an upright `rectGradient`'s `[x, y, w, h]` in device px with the
    ///     painter's rect snapping (`resolve_rect_edges`), or `nil` to skip the op.
    ///   - origin / k / kPx: shape origin and device px per unit (per axis, and for radii).
    static func pushProduction(
        _ op: Shape.Op,
        at: (Vec2) -> SIMD2<Float>,
        atUpright: (Vec2) -> SIMD2<Float>,
        directTurn: (angle: Float, pivot: SIMD2<Float>)?,
        rectEdgesPx: ([Float]) -> SIMD4<Float>?,
        origin: SIMD2<Float>,
        k: SIMD2<Float>,
        kPx: Float,
        opacity: Float,
        srgb: Bool,
        clip: SIMD4<Float>,
        fade: SIMD4<UInt32>,
        instances: inout [RenderInstance],
        marks: inout [UInt32],
        emittedMesh: inout Bool
    ) -> Bool {
        if case let .rectGradient(rect, radii, gradient) = op {
            guard rect.count >= 4, rect[2] > 0, rect[3] > 0, !gradient.isEmpty else { return true }
            if directTurn == nil {
                guard let px = rectEdgesPx(rect), px.z > 0, px.w > 0 else { return true }
                let r4 = SIMD4<Float>(
                    (radii.count > 0 ? radii[0] : 0) * kPx, (radii.count > 1 ? radii[1] : 0) * kPx,
                    (radii.count > 2 ? radii[2] : 0) * kPx, (radii.count > 3 ? radii[3] : 0) * kPx
                )
                let painted = rectSpans(rectPx: px, origin: origin, k: k, gradient: gradient,
                                        opacity: opacity, srgb: srgb) { span in
                    instances.append(RenderInstance(rect: px, radii: r4, fill: span.fill, border: span.border,
                                                    params: span.params, uv: span.uv, clip: clip, fade: fade))
                    marks.append(0)
                }
                if painted { return true }
            }
        }
        guard let (verts, tris, gradient) = mesh(of: op) else { return false }
        emittedMesh = true
        gradientTriangles(verts: verts, tris: tris, at: at, atUpright: atUpright, directTurn: directTurn,
                          gradient: gradient, opacity: opacity, srgb: srgb) { a, b, c, aa, fill in
            instances.append(triangleInstance(a, b, c, aa: aa, fill: fill, clip: clip, fade: fade))
            marks.append(0)
        }
        return true
    }

    /// Reference-painter (RuneRef `Primitive`) arm for the four gradient `Shape.Op`s: every op is
    /// sliced into straight-alpha `Primitive.triangle`s. Returns `false` for any other op.
    static func pushReference(
        _ op: Shape.Op,
        at: (Vec2) -> SIMD2<Float>,
        opacity: Float,
        srgb: Bool,
        clip: SIMD4<Float>,
        primitives: inout [Primitive]
    ) -> Bool {
        guard let (verts, tris, gradient) = mesh(of: op) else { return false }
        gradientTriangles(verts: verts, tris: tris, at: at, atUpright: at, directTurn: nil,
                          gradient: gradient, opacity: opacity, srgb: srgb) { a, b, c, aa, fill in
            let straight = fill.w > 0 ? SIMD4<Float>(fill.x / fill.w, fill.y / fill.w, fill.z / fill.w, fill.w) : .zero
            primitives.append(.triangle(v0: a, v1: b, v2: c, aaMask: UInt8(truncatingIfNeeded: aa), color: straight, clip: clip))
        }
        return true
    }
}
