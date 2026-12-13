import Foundation
import RuneRef
#if canImport(simd)
import simd
#endif

/// Analytic SDF shading, clips, shadows, gradients, and image sampling (`cpu_boot/shade.rs`).
public enum CpuBootShade {
    public static let shadowInside: Float = ShaderConstants.SHADOW_INSIDE

    @inline(__always)
    public static func clamp01(_ v: Float) -> Float {
        min(max(v, 0.0), 1.0)
    }

    @inline(__always)
    public static func mix4(_ a: SIMD4<Float>, _ b: SIMD4<Float>, _ t: Float) -> SIMD4<Float> {
        a * (1.0 - t) + b * t
    }

    @inline(__always)
    public static func sdContinuous(_ p: SIMD2<Float>, half: SIMD2<Float>, r: Float) -> Float {
        let e = CONTINUOUS_K * r
        let q = half - SIMD2(abs(p.x), abs(p.y))
        let v = SIMD2<Float>(repeating: e) - q
        if v.x <= 0.0 || v.y <= 0.0 {
            return max(-q.x, -q.y)
        }
        let u = atan2f(v.y, v.x) * (4.0 / ShaderConstants.CONTINUOUS_PI) - 1.0
        let u2 = u * u
        let c = ShaderConstants.CONTINUOUS_POLY
        return (v.x * v.x + v.y * v.y).squareRoot() - e * (c.x + u2 * (c.y + u2 * (c.z + c.w * u2)))
    }

    @inline(__always)
    public static func sdRounded(_ p: SIMD2<Float>, half: SIMD2<Float>, radii: SIMD4<Float>) -> Float {
        var r = radii.x
        if p.x > 0.0 {
            r = p.y > 0.0 ? radii.z : radii.y
        } else {
            r = p.y > 0.0 ? radii.w : radii.x
        }
        if r < 0.0 {
            return sdContinuous(p, half: half, r: min(-r, min(half.x, half.y)))
        }
        r = min(r, min(half.x, half.y))
        let q = SIMD2(abs(p.x), abs(p.y)) - half + SIMD2<Float>(repeating: r)
        let dx = max(q.x, 0), dy = max(q.y, 0)
        return min(max(q.x, q.y), 0.0) + (dx * dx + dy * dy).squareRoot() - r
    }

    @inline(__always)
    public static func ramp(_ d: Float, fade: Float) -> Float {
        if fade == 0.0 { return clamp01(d + 0.5) }
        let x = clamp01(d / abs(fade))
        if fade < 0.0 { return x }
        return x * x * (3.0 - 2.0 * x)
    }

    /// Per-instance clip state (`cpu_boot::shade::Clip`, `clip_alpha_stops`, `#1329`).
    public struct Clip: Sendable, Equatable {
        public let rect: SIMD4<Float>
        public let fadeWidth: SIMD4<Float>
        public let fadeOffset: SIMD4<Float>
        public let isStopsMask: UInt8
        public let ts: SIMD4<Float>
        public let ys: SIMD4<Float>
        public let radii: SIMD4<Float>?

        public init(
            rect: SIMD4<Float>,
            fadeWidth: SIMD4<Float>,
            fadeOffset: SIMD4<Float>,
            radii: SIMD4<Float>?,
            isStopsMask: UInt8 = 0,
            ts: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 1),
            ys: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 1)
        ) {
            self.rect = rect
            self.fadeWidth = fadeWidth
            self.fadeOffset = fadeOffset
            self.isStopsMask = isStopsMask
            self.ts = ts
            self.ys = ys
            self.radii = radii
        }

        public static func of(_ inst: RenderInstance) -> Clip {
            ofStops(inst, .zero)
        }

        public static func ofStops(_ inst: RenderInstance, _ stops: SIMD2<Float>) -> Clip {
            let decoded = unpackFade(inst.fade)
            var mask: UInt8 = 0
            for e in 0..<4 {
                if ((inst.fade.z >> UInt32(e * 8)) & 0x80) != 0 {
                    mask |= UInt8(1 << e)
                }
            }
            let (ts, ys): (SIMD4<Float>, SIMD4<Float>) = mask != 0
                ? unpackFadeStops(inst.layerFadeStops ?? stops)
                : (SIMD4<Float>(0, 0, 0, 1), SIMD4<Float>(0, 0, 0, 1))
            let rawRadii = unpackClipRadii(inst.fade.w)
            let hasRadii = inst.fade.w != 0 && (rawRadii.x != 0 || rawRadii.y != 0 || rawRadii.z != 0 || rawRadii.w != 0)
            return Clip(
                rect: inst.clip,
                fadeWidth: decoded.width,
                fadeOffset: decoded.offset,
                radii: hasRadii ? rawRadii : nil,
                isStopsMask: mask,
                ts: ts,
                ys: ys
            )
        }

        /// Margin inside `rect` beyond which `alpha(p)` is guaranteed `1.0`.
        public func inset() -> SIMD4<Float> {
            var result = SIMD4<Float>(repeating: 0.5)
            for edge in 0..<4 where fadeOffset[edge] < 1 && fadeWidth[edge] != 0 {
                result[edge] = max(0.5, abs(fadeWidth[edge]))
            }
            return result
        }

        public func alpha(_ p: SIMD2<Float>) -> Float {
            guard rect.z > rect.x, rect.w > rect.y else { return 0 }
            let hard = SIMD4<Float>(p.x - rect.x, p.y - rect.y, rect.z - p.x, rect.w - p.y)
            var a: Float = 1.0
            for edge in 0..<4 {
                let d = hard[edge], f = fadeWidth[edge], offset = fadeOffset[edge]
                let useStops = (isStopsMask & UInt8(1 << edge)) != 0
                if offset >= 1 {
                    a *= ramp(d, fade: 0)
                } else if offset > 0 {
                    let shifted = d + offset * abs(f)
                    let r = useStops ? rampFadeStops(shifted, fade: f, ts: ts, ys: ys) : ramp(shifted, fade: f)
                    a *= min(ramp(d, fade: 0), r)
                } else if useStops {
                    a *= rampFadeStops(d, fade: f, ts: ts, ys: ys)
                } else {
                    a *= ramp(d, fade: f)
                }
            }
            if let r = radii {
                let half = SIMD2<Float>((rect.z - rect.x) * 0.5, (rect.w - rect.y) * 0.5)
                let center = SIMD2<Float>(rect.x + half.x, rect.y + half.y)
                a *= clamp01(0.5 - sdRounded(p - center, half: half, radii: r))
            }
            return a
        }
    }

    @inline(__always)
    private static func gaussian(_ x: Float, sigma: Float) -> Float {
        expf(-(x * x) / (2.0 * sigma * sigma)) / (sqrtf(2.0 * ShaderConstants.CONTINUOUS_PI) * sigma)
    }

    @inline(__always)
    private static func erfApprox(_ x: Float) -> Float {
        let s: Float = x > 0 ? 1.0 : (x < 0 ? -1.0 : 0.0)
        let a = abs(x)
        if a >= 5.5 { return s }
        let c = ShaderConstants.ERF_POLY
        var r = 1.0 + (c.x + (c.y + c.z * (a * a)) * a) * a
        r = r * r
        return s - s / (r * r)
    }

    @inline(__always)
    private static func shadowRadii(_ i: RenderInstance, half: SIMD2<Float>) -> SIMD4<Float> {
        let m = max(0.0, min(half.x, half.y))
        let raw = i.uv.z > 0.0 ? SIMD4<Float>(repeating: i.radii.x) : i.radii
        return SIMD4<Float>(
            min(abs(raw.x), m),
            min(abs(raw.y), m),
            min(abs(raw.z), m),
            min(abs(raw.w), m)
        )
    }

    @inline(__always)
    private static func shadowX(x: Float, y: Float, sigma: Float, radii: SIMD4<Float>, half: SIMD2<Float>) -> Float {
        let cl = y > 0.0 ? radii.w : radii.x
        let cr = y > 0.0 ? radii.z : radii.y
        let dl = min(half.y - cl - abs(y), 0.0)
        let dr = min(half.y - cr - abs(y), 0.0)
        let left = half.x - cl + sqrtf(max(0.0, cl * cl - dl * dl))
        let right = half.x - cr + sqrtf(max(0.0, cr * cr - dr * dr))
        let k = sqrtf(0.5) / sigma
        let a = 0.5 + 0.5 * erfApprox((x - right) * k)
        let b = 0.5 + 0.5 * erfApprox((x + left) * k)
        return b - a
    }

    @inline(__always)
    public static func shadow(_ p: SIMD2<Float>, half: SIMD2<Float>, sigma: Float, radii: SIMD4<Float>) -> Float {
        let corner = max(max(radii.x, radii.y), max(radii.z, radii.w))
        if abs(p.x) <= half.x - ShaderConstants.SHADOW_INSIDE_SIGMA * sigma && abs(p.y) <= half.y - corner - ShaderConstants.SHADOW_INSIDE_SIGMA * sigma {
            return shadowInside
        }
        let lo = p.y - half.y
        let hi = p.y + half.y
        guard lo <= hi, lo.isFinite, hi.isFinite else { return 0.0 }
        let start = min(max(-ShaderConstants.SHADOW_WINDOW_SIGMA * sigma, lo), hi)
        let end = min(max(ShaderConstants.SHADOW_WINDOW_SIGMA * sigma, lo), hi)
        let step = (end - start) / Float(ShaderConstants.SHADOW_SAMPLES)
        var y = start + step * 0.5
        var v: Float = 0.0
        for _ in 0..<ShaderConstants.SHADOW_SAMPLES {
            v += shadowX(x: p.x, y: p.y - y, sigma: sigma, radii: radii, half: half) * gaussian(y, sigma: sigma) * step
            y += step
        }
        return v
    }

    /// Backwards-compatible uniform-corner overload.
    @inline(__always)
    public static func shadow(_ p: SIMD2<Float>, half: SIMD2<Float>, sigma: Float, corner: Float) -> Float {
        shadow(p, half: half, sigma: sigma, radii: SIMD4<Float>(repeating: corner))
    }

    public struct ShadowRow: Sendable {
        public let y: UInt32
        public let py: Float
        public let samples: [(left: Float, right: Float, g: Float)]
        public let step: Float
        public let half: SIMD2<Float>
        public let sigma: Float
        public let corner: Float
        public let k: Float
        public let mid: (Float, Float)
        public let centerY: Float

        public func key() -> UInt64 {
            var h: UInt64 = 0xcbf2_9ce4_8422_2325
            for s in samples {
                h = (h ^ UInt64(s.left.bitPattern)) &* 0x100000001b3
                h = (h ^ UInt64(s.right.bitPattern)) &* 0x100000001b3
                h = (h ^ UInt64(s.g.bitPattern)) &* 0x100000001b3
            }
            h = (h ^ UInt64(step.bitPattern)) &* 0x100000001b3
            return h
        }

        public func inside(_ dx: Float) -> Bool {
            abs(dx) <= half.x - ShaderConstants.SHADOW_INSIDE_SIGMA * sigma && abs(py - centerY) <= half.y - corner - ShaderConstants.SHADOW_INSIDE_SIGMA * sigma
        }

        public func flat() -> (Float, Float)? {
            if abs(py - centerY) <= half.y - corner - ShaderConstants.SHADOW_INSIDE_SIGMA * sigma {
                let reach = half.x - ShaderConstants.SHADOW_INSIDE_SIGMA * sigma
                return reach > 0 ? (reach, shadowInside) : nil
            }
            return mid.0 > 0 ? mid : nil
        }

        var zeroReach: Float {
            var extent = half.x
            for s in samples { extent = max(extent, max(s.left, s.right)) }
            extent += 5.5 / k
            return extent.isFinite ? extent + abs(extent) * 1e-6 + 1e-3 : .infinity
        }

        public func sum(_ dx: Float) -> Float {
            if step == 0.0 { return 0.0 }
            if abs(dx) <= mid.0 { return mid.1 }
            var v: Float = 0.0
            for (left, right, g) in samples {
                let b = 0.5 + 0.5 * erfApprox((dx + left) * k)
                let a = 0.5 + 0.5 * erfApprox((dx - right) * k)
                v += (b - a) * g * step
            }
            return v
        }
    }

    public static func shadowRow(_ i: RenderInstance, y: UInt32, py: Float) -> ShadowRow {
        let half = SIMD2<Float>(i.rect.z * 0.5, i.rect.w * 0.5)
        let centerY = i.rect.y + half.y
        let sigma = max(i.params.z, ShaderConstants.SHADOW_MIN_SIGMA)
        return shadowRow(y: y, py: py, centerY: centerY, half: half, sigma: sigma,
                         radii: shadowRadii(i, half: half))
    }

    static func insetShadowRow(_ i: RenderInstance, y: UInt32, py: Float) -> ShadowRow {
        let half = SIMD2(i.rect.z, i.rect.w) * 0.5
        let spread = i.params.x
        let inner = SIMD2(max(half.x - spread, 0), max(half.y - spread, 0))
        let limit = min(inner.x, inner.y)
        var radii = i.radii
        for k in 0..<4 { radii[k] = min(max(abs(radii[k]) - spread, 0), limit) }
        // Keep the two subtractions in the shader's order. Combining the
        // translated center in advance can change an edge by a float ULP.
        let v = (py - (i.rect.y + half.y)) - i.uv.y
        return shadowRow(y: y, py: v, centerY: 0, half: inner, sigma: i.params.z, radii: radii)
    }

    private static func shadowRow(y: UInt32, py: Float, centerY: Float, half: SIMD2<Float>,
                                  sigma: Float, radii: SIMD4<Float>) -> ShadowRow {
        let corner = max(max(radii.x, radii.y), max(radii.z, radii.w))
        let relY = py - centerY
        let lo = relY - half.y
        let hi = relY + half.y
        let k = sqrtf(0.5) / sigma
        guard lo <= hi, lo.isFinite, hi.isFinite else {
            return ShadowRow(y: y, py: py, samples: [], step: 0, half: half, sigma: sigma, corner: corner, k: k, mid: (0, 0), centerY: centerY)
        }
        let start = min(max(-ShaderConstants.SHADOW_WINDOW_SIGMA * sigma, lo), hi)
        let end = min(max(ShaderConstants.SHADOW_WINDOW_SIGMA * sigma, lo), hi)
        let step = (end - start) / Float(ShaderConstants.SHADOW_SAMPLES)
        var samples: [(Float, Float, Float)] = []
        samples.reserveCapacity(4)
        var minExtent: Float = .infinity
        // Preserve the exact addition sequence used by shadow(_:half:sigma:radii:).
        // Multiplying the row index by the step can change a coverage bit.
        var nextY = start + step * 0.5
        for _ in 0..<ShaderConstants.SHADOW_SAMPLES {
            let yOff = nextY
            nextY += step
            let sy = relY - yOff
            let cl = sy > 0.0 ? radii.w : radii.x
            let cr = sy > 0.0 ? radii.z : radii.y
            let dl = min(half.y - cl - abs(sy), 0.0)
            let dr = min(half.y - cr - abs(sy), 0.0)
            let left = half.x - cl + sqrtf(max(0.0, cl * cl - dl * dl))
            let right = half.x - cr + sqrtf(max(0.0, cr * cr - dr * dr))
            minExtent = min(minExtent, min(left, right))
            let g = gaussian(yOff, sigma: sigma)
            samples.append((left, right, g))
        }
        let reach = minExtent - 5.5 / k
        var v: Float = 0.0
        for (_, _, g) in samples {
            v += g * step
        }
        let mid = (reach - abs(reach) * 1e-6 - 1e-3, v)
        return ShadowRow(
            y: y,
            py: py,
            samples: samples,
            step: step,
            half: half,
            sigma: sigma,
            corner: corner,
            k: k,
            mid: mid,
            centerY: centerY
        )
    }

    public static func shadowCov(_ i: RenderInstance, row: ShadowRow, px: Float, cov: Float) -> SIMD4<Float> {
        var c = cov
        if i.uv.z > 0.0 {
            let hole = SIMD2<Float>(i.uv.z * 0.5, i.uv.w * 0.5)
            let at = SIMD2<Float>(px - (i.rect.x + i.uv.x + hole.x), row.py - (i.rect.y + i.uv.y + hole.y))
            c *= clamp01(0.5 + sdRounded(at, half: hole, radii: SIMD4<Float>(repeating: i.radii.w)))
        }
        return i.fill * c
    }

    public static func segment(_ p: SIMD2<Float>, a: SIMD2<Float>, b: SIMD2<Float>, hw: Float, roundCap: Bool) -> Float {
        let w = max(hw, 0.5)
        let weight = min(hw * 2.0, 1.0)
        let ab = b - a
        let len = hypotf(ab.x, ab.y)
        let ap = p - a
        let d: Float
        if len < ShaderConstants.SEGMENT_MIN_LEN {
            if !roundCap { return 0.0 }
            d = hypotf(ap.x, ap.y) - w
        } else {
            let dir = ab / len
            let along = ap.x * dir.x + ap.y * dir.y
            if roundCap {
                let t = min(max(along, 0.0), len)
                let dx = ap.x - dir.x * t
                let dy = ap.y - dir.y * t
                d = hypotf(dx, dy) - w
            } else {
                let across = abs(dir.x * ap.y - dir.y * ap.x)
                let qx = abs(along - len * 0.5) - len * 0.5
                let qy = across - w
                d = min(max(qx, qy), 0.0) + hypotf(max(qx, 0.0), max(qy, 0.0))
            }
        }
        return clamp01(0.5 - d) * weight
    }

    private static func edge(_ p: SIMD2<Float>, a: SIMD2<Float>, b: SIMD2<Float>, c: SIMD2<Float>) -> Float {
        let e = b - a
        let l = max(hypotf(e.x, e.y), ShaderConstants.EDGE_EPSILON)
        let n = SIMD2<Float>(-e.y / l, e.x / l)
        let s: Float = ((c.x - a.x) * n.x + (c.y - a.y) * n.y) >= 0.0 ? 1.0 : -1.0
        return ((p.x - a.x) * n.x + (p.y - a.y) * n.y) * s
    }

    private static func owns(_ p: SIMD2<Float>, a: SIMD2<Float>, b: SIMD2<Float>, c: SIMD2<Float>) -> Bool {
        let swap = a.x > b.x || (a.x == b.x && a.y > b.y)
        let lo = swap ? b : a
        let hi = swap ? a : b
        let e = hi - lo
        let side = e.x * (c.y - lo.y) - e.y * (c.x - lo.x)
        let v = e.x * (p.y - lo.y) - e.y * (p.x - lo.x)
        return side > 0.0 ? (v >= 0.0) : (v < 0.0)
    }

    private static func soft(_ p: SIMD2<Float>, a: SIMD2<Float>, b: SIMD2<Float>, c: SIMD2<Float>) -> Float {
        let d = edge(p, a: a, b: b, c: c)
        let e = b - a
        let t = ((p.x - a.x) * e.x + (p.y - a.y) * e.y) / max(e.x * e.x + e.y * e.y, ShaderConstants.EDGE_EPSILON)
        if t < 0.0 || t > 1.0 { return d >= 0.0 ? 1.0 : 0.0 }
        return clamp01(d + 0.5)
    }

    @inline(__always)
    static func triangleMask(_ value: Float) -> UInt32 {
        guard value > 0 else { return 0 }
        guard value < Float(UInt32.max) else { return .max }
        return UInt32(value + 0.5)
    }

    public static func triangle(_ p: SIMD2<Float>, a: SIMD2<Float>, b: SIMD2<Float>, c: SIMD2<Float>, aa: UInt32) -> Float {
        var cov: Float = 1.0
        let edges: [(UInt32, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>)] = [
            (ShaderConstants.TRIANGLE_AA_AB, a, b, c),
            (ShaderConstants.TRIANGLE_AA_BC, b, c, a),
            (ShaderConstants.TRIANGLE_AA_CA, c, a, b),
        ]
        for (bit, u, v, w) in edges {
            if (aa & bit) != 0 {
                cov *= soft(p, a: u, b: v, c: w)
            } else if !owns(p, a: u, b: v, c: w) {
                return 0.0
            }
        }
        return cov
    }

    public static func ringArc(p: SIMD2<Float>, size: SIMD2<Float>, radii: SIMD4<Float>, bw: Float) -> (Float, Float) {
        let h = bw * 0.5
        let half = size * 0.5
        let m = min(half.x, half.y)
        let rc = SIMD4<Float>(
            max(min(abs(radii.x), m) - h, 0.0),
            max(min(abs(radii.y), m) - h, 0.0),
            max(min(abs(radii.z), m) - h, 0.0),
            max(min(abs(radii.w), m) - h, 0.0)
        )
        let e = rc + SIMD4<Float>(repeating: h)
        let arc = rc * ShaderConstants.QUARTER_TURN
        let sTr = max(size.x - bw - rc.x - rc.y, 0.0)
        let sRight = sTr + arc.y
        let sBr = sRight + max(size.y - bw - rc.y - rc.z, 0.0)
        let sBottom = sBr + arc.z
        let sBl = sBottom + max(size.x - bw - rc.z - rc.w, 0.0)
        let sLeft = sBl + arc.w
        let sTl = sLeft + max(size.y - bw - rc.w - rc.x, 0.0)

        let top = p.x - e.x
        let right = sRight + p.y - e.y
        let bottom = sBottom + size.x - e.z - p.x
        let left = sLeft + size.y - e.w - p.y

        let s: Float
        if p.x > half.x {
            if p.y > half.y {
                let vx = p.x - (size.x - e.z)
                let vy = p.y - (size.y - e.z)
                if vx > 0.0 && vy > 0.0 {
                    s = sBr + atan2f(vy, vx) * rc.z
                } else if size.x - p.x < size.y - p.y {
                    s = right
                } else {
                    s = bottom
                }
            } else {
                let vx = p.x - (size.x - e.y)
                let vy = p.y - e.y
                if vx > 0.0 && vy < 0.0 {
                    s = sTr + atan2f(vx, -vy) * rc.y
                } else if size.x - p.x < p.y {
                    s = right
                } else {
                    s = top
                }
            }
        } else if p.y > half.y {
            let vx = p.x - e.w
            let vy = p.y - (size.y - e.w)
            if vx < 0.0 && vy > 0.0 {
                s = sBl + atan2f(-vx, vy) * rc.w
            } else if p.x < size.y - p.y {
                s = left
            } else {
                s = bottom
            }
        } else {
            let vx = p.x - e.x
            let vy = p.y - e.x
            if vx < 0.0 && vy < 0.0 {
                s = sTl + atan2f(-vy, -vx) * rc.x
            } else if p.x < p.y {
                s = left
            } else {
                s = top
            }
        }
        return (s, sTl + arc.x)
    }

    public static func dashCov(s: Float, total: Float, d: SIMD3<Float>) -> Float {
        let nominal = d.x + d.y
        if nominal <= 1e-6 { return 1.0 }
        let k = max(total, ShaderConstants.DASH_MIN_TOTAL) / (max(floorf(total / nominal + 0.5), 1.0) * nominal)
        let period = nominal * k
        let dash = d.x * k
        let a = s + d.z * k - dash * 0.5
        let m = a - period * floorf(a / period + 0.5)
        return clamp01(dash * 0.5 - abs(m) + 0.5)
    }

    private static func borderOver(
        fill: SIMD4<Float>,
        edge: SIMD4<Float>,
        d: Float,
        innerD: Float,
        soft: Float,
        bw: Float,
        opacity: Float,
        shrink: Bool
    ) -> SIMD4<Float> {
        let cov = clamp01(0.5 - d / (soft * 2.0))
        let ring = max(cov - clamp01(0.5 - innerD / (soft * 2.0)), 0.0)
        let hide = clamp01(edge.w / min(max(opacity, ShaderConstants.OPACITY_EPSILON), 1.0))
        let under = clamp01(0.5 - (d + (shrink && hide > ShaderConstants.OPAQUE_HIDE_THRESHOLD ? bw * 0.5 : 0.0)) / (soft * 2.0))
        return edge * ring + fill * (under * (1.0 - hide * ring))
    }

    static func boxCov(_ p: SIMD2<Float>, half: SIMD2<Float>, radii: SIMD4<Float>) -> Float {
        let r = p.x > 0.0 ? (p.y > 0.0 ? radii.z : radii.y) : (p.y > 0.0 ? radii.w : radii.x)
        if r == 0.0 {
            let ex = clamp01(min(half.x, p.x + 0.5) - max(-half.x, p.x - 0.5))
            let ey = clamp01(min(half.y, p.y + 0.5) - max(-half.y, p.y - 0.5))
            return ex * ey
        }
        return clamp01(0.5 - sdRounded(p, half: half, radii: radii))
    }

    public static func sidesInner(_ i: RenderInstance, center: SIMD2<Float>, half: SIMD2<Float>) -> (SIMD2<Float>, SIMD2<Float>, SIMD4<Float>) {
        let w = i.uv
        let ih = SIMD2<Float>(max(half.x - (w.y + w.w) * 0.5, 0.0), max(half.y - (w.x + w.z) * 0.5, 0.0))
        let ic = SIMD2<Float>(center.x + (w.w - w.y) * 0.5, center.y + (w.x - w.z) * 0.5)
        let cut = SIMD4<Float>(max(w.x, w.w), max(w.x, w.y), max(w.z, w.y), max(w.z, w.w))
        let r = i.radii
        let ir = SIMD4<Float>(
            copysignf(max(abs(r.x) - cut.x, 0.0), r.x),
            copysignf(max(abs(r.y) - cut.y, 0.0), r.y),
            copysignf(max(abs(r.z) - cut.z, 0.0), r.z),
            copysignf(max(abs(r.w) - cut.w, 0.0), r.w)
        )
        return (ic, ih, ir)
    }

    public static func hasSides(_ i: RenderInstance) -> Bool {
        i.uv.z >= 0 && i.uv != .zero && !(i.uv.z == 0 && i.uv.w < 0)
    }

    static func sdSlanted(_ p: SIMD2<Float>, half: SIMD2<Float>, radii: SIMD4<Float>, tangent: Float) -> Float {
        guard tangent != 0, tangent.isFinite, half.y > 0 else { return sdRounded(p, half: half, radii: radii) }
        let limit = half.x / half.y
        let t = max(-limit, min(limit, tangent))
        let c = 1 / sqrtf(1 + t * t)
        let h = SIMD2(max(0, half.x - abs(t) * half.y) * c, half.y)
        return sdRounded(SIMD2((p.x + t * p.y) * c, p.y), half: h, radii: radii)
    }

    public static func boxes(_ i: RenderInstance, kind: UInt32, p: SIMD2<Float>) -> SIMD4<Float> {
        let half = SIMD2<Float>(i.rect.z * 0.5, i.rect.w * 0.5)
        let center = SIMD2<Float>(i.rect.x + half.x, i.rect.y + half.y)
        let q = p - center
        let soft = max(i.params.z, ShaderConstants.SOFT_MIN)
        let tY = clamp01((p.y - i.rect.y) / max(i.rect.w, 1.0))

        switch kind {
        case 0: // KIND_RECT
            let d = sdSlanted(q, half: half, radii: i.radii, tangent: i.boxSlant)
            let bw = i.params.x
            if bw <= 0.0 {
                return i.fill * clamp01(0.5 - d / (soft * 2.0))
            }
            let sides = hasSides(i)
            let innerD: Float
            if sides {
                let (ic, ih, ir) = sidesInner(i, center: center, half: half)
                innerD = sdRounded(p - ic, half: ih, radii: ir)
            } else {
                innerD = d + bw
            }
            return borderOver(
                fill: i.fill,
                edge: i.border,
                d: d,
                innerD: innerD,
                soft: soft,
                bw: bw,
                opacity: i.params.w,
                shrink: !sides && (i.radii != .zero || i.boxSlant != 0)
            )
        case 1: // KIND_SHADOW
            let sigma = max(i.params.z, ShaderConstants.SHADOW_MIN_SIGMA)
            let radii = shadowRadii(i, half: half)
            var cov = shadow(q, half: half, sigma: sigma, radii: radii)
            if i.uv.z > 0.0 {
                let hole = SIMD2<Float>(i.uv.z * 0.5, i.uv.w * 0.5)
                let at = SIMD2<Float>(p.x - (i.rect.x + i.uv.x + hole.x), p.y - (i.rect.y + i.uv.y + hole.y))
                cov *= clamp01(0.5 + sdRounded(at, half: hole, radii: SIMD4<Float>(repeating: i.radii.w)))
            }
            return i.fill * cov
        case 3: // KIND_INSET
            let spread = i.params.x
            let ih = SIMD2<Float>(max(half.x - spread, 0.0), max(half.y - spread, 0.0))
            let qs = SIMD2<Float>(q.x - i.uv.x, q.y - i.uv.y)
            let lit: Float
            if i.params.z < ShaderConstants.INSET_SHARP_SIGMA {
                let ir = SIMD4<Float>(
                    copysignf(max(abs(i.radii.x) - spread, 0.0), i.radii.x),
                    copysignf(max(abs(i.radii.y) - spread, 0.0), i.radii.y),
                    copysignf(max(abs(i.radii.z) - spread, 0.0), i.radii.z),
                    copysignf(max(abs(i.radii.w) - spread, 0.0), i.radii.w)
                )
                lit = boxCov(qs, half: ih, radii: ir)
            } else {
                let m = min(ih.x, ih.y)
                let ir = SIMD4<Float>(
                    min(max(abs(i.radii.x) - spread, 0.0), m),
                    min(max(abs(i.radii.y) - spread, 0.0), m),
                    min(max(abs(i.radii.z) - spread, 0.0), m),
                    min(max(abs(i.radii.w) - spread, 0.0), m)
                )
                lit = shadow(qs, half: ih, sigma: i.params.z, radii: ir)
            }
            return i.fill * (boxCov(q, half: half, radii: i.radii) * (1.0 - clamp01(lit)))
        case 4: // KIND_GRADIENT
            let d = sdRounded(q, half: half, radii: i.radii)
            let bw = i.params.x
            if bw > 0.0 {
                return borderOver(
                    fill: i.fill,
                    edge: mix4(i.border, i.uv, tY),
                    d: d,
                    innerD: d + bw,
                    soft: soft,
                    bw: bw,
                    opacity: i.params.w,
                    shrink: i.radii != .zero
                )
            }
            return mix4(i.fill, i.uv, tY) * clamp01(0.5 - d / (soft * 2.0))
        case 5: // KIND_SEGMENT
            return i.fill * segment(p, a: SIMD2<Float>(i.radii.x, i.radii.y), b: SIMD2<Float>(i.radii.z, i.radii.w), hw: i.params.x, roundCap: i.params.z > 0.5)
        case 6: // KIND_TRIANGLE
            return i.fill * triangle(p, a: SIMD2<Float>(i.radii.x, i.radii.y), b: SIMD2<Float>(i.radii.z, i.radii.w), c: SIMD2<Float>(i.uv.x, i.uv.y), aa: triangleMask(i.params.x))
        case 10: // KIND_DASHED
            if i.uv.w > 0.5 {
                let local = SIMD2(p.x - i.rect.x, p.y - i.rect.y)
                return i.fill * decorationLineCoverage(local: local, size: [i.rect.z, i.rect.w],
                                                       thickness: i.params.x, pattern: i.uv)
            }
            let d = sdRounded(q, half: half, radii: i.radii)
            let bw = i.params.x
            let ring = clamp01(0.5 - d / (soft * 2.0)) - clamp01(0.5 - (d + bw) / (soft * 2.0))
            if ring == 0 { return .zero }
            let (s, total) = ringArc(p: SIMD2<Float>(p.x - i.rect.x, p.y - i.rect.y), size: SIMD2<Float>(i.rect.z, i.rect.w), radii: i.radii, bw: bw)
            return mix4(i.fill, i.border, tY) * (ring * dashCov(s: s, total: total, d: SIMD3<Float>(i.uv.x, i.uv.y, i.uv.z)))
        case 11: // KIND_RADIAL
            return radial(i, p: p, inside: false)
        default:
            return .zero
        }
    }

    public static func radial(_ i: RenderInstance, p: SIMD2<Float>, inside: Bool) -> SIMD4<Float> {
        let half = SIMD2<Float>(i.rect.z * 0.5, i.rect.w * 0.5)
        let q = SIMD2<Float>(p.x - (i.rect.x + half.x), p.y - (i.rect.y + half.y))
        let soft = max(i.params.z, ShaderConstants.SOFT_MIN)
        let t0Raw = i.params.x
        let t1Raw = i.params.w
        let lowerOpen = t0Raw >= ShaderConstants.RADIAL_OPEN_THRESHOLD
        let upperOpen = t1Raw >= ShaderConstants.RADIAL_OPEN_THRESHOLD
        let t0 = lowerOpen ? t0Raw - ShaderConstants.RADIAL_OPEN_OFFSET : t0Raw
        let t1 = upperOpen ? t1Raw - ShaderConstants.RADIAL_OPEN_OFFSET : t1Raw
        let t: Float
        if i.uv.z > 0.0 {
            let dx = (p.x - i.rect.x - i.uv.x) / i.uv.z
            let dy = (p.y - i.rect.y - i.uv.y) / i.uv.w
            t = hypotf(dx, dy)
        } else if i.uv.z < 0.0 {
            // Conic (`uv` = `[cx, cy, -1, from_angle]`): CSS angle, 0 at 12 o'clock, clockwise.
            let dx = p.x - i.rect.x - i.uv.x
            let dy = p.y - i.rect.y - i.uv.y
            let a = (dx != 0.0 || dy != 0.0 ? atan2f(dx, -dy) : 0.0) - i.uv.w
            let turn = a * (1.0 / (2.0 * Float.pi))
            t = turn - turn.rounded(.down)
        } else {
            t = 0.5 + (q.x * i.uv.x + q.y * i.uv.y)
        }
        if (lowerOpen && t < t0) || (upperOpen && t >= t1) {
            return .zero
        }
        let cov: Float = inside ? 1.0 : clamp01(0.5 - sdSlanted(q, half: half, radii: i.radii, tangent: i.boxSlant) / (soft * 2.0))
        let u: Float = t1 <= t0 + ShaderConstants.RADIAL_STOP_EPSILON ? (t >= t0 ? 1.0 : 0.0) : clamp01((t - t0) / (t1 - t0))
        return mix4(i.fill, i.border, u) * cov
    }

    public static func linearRowOutside(_ i: RenderInstance, py: Float, x0: Float, x1: Float) -> Bool {
        if i.uv.z != 0.0 { return false }
        let cx = i.rect.x + i.rect.z * 0.5
        let cy = i.rect.y + i.rect.w * 0.5
        let ta = 0.5 + ((x0 - cx) * i.uv.x + (py - cy) * i.uv.y)
        let tb = 0.5 + ((x1 - cx) * i.uv.x + (py - cy) * i.uv.y)
        let t0Raw = i.params.x
        let t1Raw = i.params.w
        return (t0Raw >= ShaderConstants.RADIAL_OPEN_THRESHOLD && ta < t0Raw - ShaderConstants.RADIAL_OPEN_OFFSET && tb < t0Raw - ShaderConstants.RADIAL_OPEN_OFFSET)
            || (t1Raw >= ShaderConstants.RADIAL_OPEN_THRESHOLD && ta >= t1Raw - ShaderConstants.RADIAL_OPEN_OFFSET && tb >= t1Raw - ShaderConstants.RADIAL_OPEN_OFFSET)
    }

    private static let srgbTables: (decoded: [Float], roundTrip: [Float]) = {
        func decode(_ c: Float) -> Float {
            c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4)
        }
        func encode(_ c: Float) -> Float {
            let x = min(max(c, 0.0), 1.0)
            return x <= 0.0031308 ? x * 12.92 : 1.055 * powf(x, 1.0 / 2.4) - 0.055
        }
        var dec = [Float](repeating: 0, count: 256)
        var rt = [Float](repeating: 0, count: 256)
        for v in 0..<256 {
            let d = decode(Float(v) / 255.0)
            dec[v] = d
            rt[v] = encode(d)
        }
        return (dec, rt)
    }()

    private static func srgbEncode(_ c: Float) -> Float {
        let x = min(max(c, 0.0), 1.0)
        return x <= 0.0031308 ? x * 12.92 : 1.055 * powf(x, 1.0 / 2.4) - 0.055
    }

    public static func imageTexel(_ page: CpuBootImage, x: Int, y: Int, premultiplied: Bool, srgbBlend: Bool = true, primaries: ImagePrimaries = .srgb, linearInput: Bool = false) -> SIMD4<Float> {
        guard x >= 0, y >= 0, x < page.width, y < page.height else { return .zero }
        let (row, overflow) = y.multipliedReportingOverflow(by: page.width)
        guard !overflow, row < page.data.count / 4, x < page.data.count / 4 - row else { return .zero }
        let at = (row + x) * 4
        let c0 = page.data[at]
        let c1 = page.data[at + 1]
        let c2 = page.data[at + 2]
        let c3 = page.data[at + 3]
        let a = Float(c3) / 255.0
        if primaries != .srgb || linearInput {
            guard a > 0 else { return .zero }
            let dec = srgbTables.decoded
            var linear = linearInput ? SIMD3(Float(c0), Float(c1), Float(c2)) / 255
                                     : SIMD3(dec[Int(c0)], dec[Int(c1)], dec[Int(c2)])
            if premultiplied && a < 1 { linear /= a }
            return SIMD4(primaries.convert(linear, srgbBlend: srgbBlend) * a, a)
        }
        if !srgbBlend {
            let dec = srgbTables.decoded
            if premultiplied {
                return SIMD4<Float>(dec[Int(c0)], dec[Int(c1)], dec[Int(c2)], a)
            }
            if a <= 0.0 { return .zero }
            return SIMD4<Float>(dec[Int(c0)] * a, dec[Int(c1)] * a, dec[Int(c2)] * a, a)
        }
        if a <= 0.0 { return .zero }
        let rt = srgbTables.roundTrip
        if !premultiplied {
            return SIMD4<Float>(rt[Int(c0)] * a, rt[Int(c1)] * a, rt[Int(c2)] * a, a)
        }
        if c3 == 255 {
            return SIMD4<Float>(rt[Int(c0)], rt[Int(c1)], rt[Int(c2)], 1.0)
        }
        let dec = srgbTables.decoded
        return SIMD4<Float>(
            srgbEncode(dec[Int(c0)] / a) * a,
            srgbEncode(dec[Int(c1)] / a) * a,
            srgbEncode(dec[Int(c2)] / a) * a,
            a
        )
    }

    /// Saturating `Float -> Int` clamped to `Int32.min...Int32.max`, mirroring Rust `f32 as i32`.
    @inline(__always)
    static func saturatingInt32(_ v: Float) -> Int {
        if v.isNaN { return 0 }
        if v >= 2_147_483_648.0 { return Int(Int32.max) }
        if v <= -2_147_483_648.0 { return Int(Int32.min) }
        return Int(v)
    }

    /// Saturating `Float -> UInt32`, mirroring Rust `f32 as u32`.
    @inline(__always)
    static func saturatingUInt32(_ v: Float) -> UInt32 {
        if v.isNaN || v <= 0.0 { return 0 }
        if v >= 4_294_967_296.0 { return UInt32.max }
        return UInt32(v)
    }

    /// Wraps integer texel index `k` into `[0, n)` (`n >= 1`), mirroring `shader.wgsl::wrap_texel`.
    @inline(__always)
    public static func wrapTexel(_ k: Int, count n: Int, mode: UInt32) -> Int {
        guard n > 0 else { return 0 }
        let k64 = Int64(k)
        let n64 = Int64(n)
        if mode == 3 { // IMAGE_WRAP_REPEAT
            var m = k64 % n64
            if m < 0 { m += n64 }
            return Int(m)
        }
        if mode == 4 { // IMAGE_WRAP_MIRROR
            let p = 2 * n64
            var m = k64 % p
            if m < 0 { m += p }
            return Int(m >= n64 ? (p - 1 - m) : m)
        }
        return Int(min(max(k64, 0), n64 - 1))
    }

    public static func image(_ i: RenderInstance, page: CpuBootImage, p: SIMD2<Float>, srgbBlend: Bool = true) -> SIMD4<Float> {
        guard page.width > 0, page.height > 0,
              i.rect.z > 0, i.rect.w > 0,
              i.rect.z.isFinite, i.rect.w.isFinite,
              i.uv.x.isFinite, i.uv.y.isFinite, i.uv.z.isFinite, i.uv.w.isFinite
        else { return .zero }

        let half = SIMD2<Float>(i.rect.z * 0.5, i.rect.w * 0.5)
        let d = sdRounded(SIMD2<Float>(p.x - i.rect.x - half.x, p.y - i.rect.y - half.y), half: half, radii: i.radii)
        let flags: UInt32 = i.params.z.isFinite ? saturatingUInt32(max(0.0, i.params.z) + 0.5) : 0
        let pm = (flags & IMAGE_FLAG_PREMULTIPLIED) != 0
        let tinted = (flags & IMAGE_FLAG_TINT) != 0
        let primaries = tinted ? ImagePrimaries.srgb : ImagePrimaries(flags: flags)
        let linearInput = flags & IMAGE_FLAG_LINEAR != 0
        let centred = p.x.isFinite && p.y.isFinite
            && (p.x - 0.5).rounded(.down) == p.x - 0.5 && (p.y - 0.5).rounded(.down) == p.y - 0.5
        let nearest = (flags & IMAGE_FLAG_NEAREST) != 0 || (centred && isUnitAlignedImage(i))
        let wrap: UInt32 = i.params.w.isFinite ? saturatingUInt32(max(0.0, i.params.w) + 0.5) : 0

        let c: SIMD4<Float>
        if wrap <= 1 {
            // Preserve Swift's `hasBounds` sub-texel crop compatibility when `wrap <= 1` and `i.border` carries atlas bounds.
            let hasBounds = i.border.z > i.border.x && i.border.w > i.border.y
            let uCoord = (p.x - i.rect.x) / i.rect.z
            let vCoord = (p.y - i.rect.y) / i.rect.w
            guard uCoord.isFinite, vCoord.isFinite else { return .zero }
            func clampRange(start: Float, span: Float, lowerBound: Float, upperBound: Float, count: Int) -> (lo: Int, hi: Int) {
                let end = start + span
                let lower = min(Float(count), max(0, hasBounds ? lowerBound : min(start, end)))
                let upper = min(Float(count), max(0, hasBounds ? upperBound : max(start, end)))
                let lo = min(count - 1, Int(floorf(lower + lower * Float.ulpOfOne)))
                let hi = min(count - 1, max(lo, Int(ceilf(upper - upper * Float.ulpOfOne)) - 1))
                return (lo, hi)
            }
            let rx = clampRange(start: i.uv.x, span: i.uv.z, lowerBound: i.border.x, upperBound: i.border.z, count: page.width)
            let ry = clampRange(start: i.uv.y, span: i.uv.w, lowerBound: i.border.y, upperBound: i.border.w, count: page.height)
            if nearest {
                let tx = min(rx.hi, max(rx.lo, saturatingInt32(floorf(i.uv.x + uCoord * i.uv.z))))
                let ty = min(ry.hi, max(ry.lo, saturatingInt32(floorf(i.uv.y + vCoord * i.uv.w))))
                c = imageTexel(page, x: tx, y: ty, premultiplied: pm, srgbBlend: srgbBlend, primaries: primaries, linearInput: linearInput)
            } else {
                let pxF = min(Float(rx.hi), max(Float(rx.lo), i.uv.x + uCoord * i.uv.z - 0.5))
                let pyF = min(Float(ry.hi), max(Float(ry.lo), i.uv.y + vCoord * i.uv.w - 0.5))
                let bx = floorf(pxF)
                let by = floorf(pyF)
                let fx = pxF - bx
                let fy = pyF - by
                let tx0 = Int(bx), tx1 = min(tx0 + 1, rx.hi)
                let ty0 = Int(by), ty1 = min(ty0 + 1, ry.hi)
                let top = mix4(imageTexel(page, x: tx0, y: ty0, premultiplied: pm, srgbBlend: srgbBlend, primaries: primaries, linearInput: linearInput),
                               imageTexel(page, x: tx1, y: ty0, premultiplied: pm, srgbBlend: srgbBlend, primaries: primaries, linearInput: linearInput), fx)
                let bottom = mix4(imageTexel(page, x: tx0, y: ty1, premultiplied: pm, srgbBlend: srgbBlend, primaries: primaries, linearInput: linearInput),
                                  imageTexel(page, x: tx1, y: ty1, premultiplied: pm, srgbBlend: srgbBlend, primaries: primaries, linearInput: linearInput), fx)
                c = mix4(top, bottom, fy)
            }
        } else if i.border.z > 0.0 && i.border.w > 0.0
                    && i.border.x.isFinite && i.border.y.isFinite
                    && i.border.z.isFinite && i.border.w.isFinite {
            let loX32 = Int32(clamping: saturatingInt32(i.uv.x))
            let loY32 = Int32(clamping: saturatingInt32(i.uv.y))
            let hiX32 = Int32(clamping: Int64(loX32) + Int64(max(saturatingInt32(i.uv.z) - 1, 0)))
            let hiY32 = Int32(clamping: Int64(loY32) + Int64(max(saturatingInt32(i.uv.w) - 1, 0)))
            let loX = Int(loX32)
            let loY = Int(loY32)
            let dimX = max(Int(Int64(hiX32) - Int64(loX32) + 1), 1)
            let dimY = max(Int(Int64(hiY32) - Int64(loY32) + 1), 1)
            var uvX = (p.x - i.border.x) * i.uv.z / i.border.z
            var uvY = (p.y - i.border.y) * i.uv.w / i.border.w
            guard uvX.isFinite, uvY.isFinite else { return .zero }
            if wrap == 2 { // IMAGE_WRAP_EXTEND
                uvX = min(max(uvX, -1.0), Float(dimX) + 1.0)
                uvY = min(max(uvY, -1.0), Float(dimY) + 1.0)
            } else {
                let scale: Float = wrap == 4 ? 2.0 : 1.0
                let periodX = Float(dimX) * scale
                let periodY = Float(dimY) * scale
                if periodX > 0.0 && periodX.isFinite && abs(uvX) > 1_048_576.0 {
                    uvX = fmodf(uvX, periodX)
                    if uvX < 0.0 { uvX += periodX }
                }
                if periodY > 0.0 && periodY.isFinite && abs(uvY) > 1_048_576.0 {
                    uvY = fmodf(uvY, periodY)
                    if uvY < 0.0 { uvY += periodY }
                }
            }
            if nearest {
                let tx = loX &+ wrapTexel(saturatingInt32(floorf(uvX)), count: dimX, mode: wrap)
                let ty = loY &+ wrapTexel(saturatingInt32(floorf(uvY)), count: dimY, mode: wrap)
                c = imageTexel(page, x: tx, y: ty, premultiplied: pm, srgbBlend: srgbBlend, primaries: primaries, linearInput: linearInput)
            } else {
                let localX = uvX - 0.5
                let localY = uvY - 0.5
                let baseX = floorf(localX)
                let baseY = floorf(localY)
                let fx = localX - baseX
                let fy = localY - baseY
                let bx = saturatingInt32(baseX)
                let by = saturatingInt32(baseY)
                let bx1 = bx == Int(Int32.max) ? Int(Int32.max) : bx + 1
                let by1 = by == Int(Int32.max) ? Int(Int32.max) : by + 1
                let tx0 = loX &+ wrapTexel(bx, count: dimX, mode: wrap)
                let ty0 = loY &+ wrapTexel(by, count: dimY, mode: wrap)
                let tx1 = loX &+ wrapTexel(bx1, count: dimX, mode: wrap)
                let ty1 = loY &+ wrapTexel(by1, count: dimY, mode: wrap)
                let top = mix4(imageTexel(page, x: tx0, y: ty0, premultiplied: pm, srgbBlend: srgbBlend, primaries: primaries, linearInput: linearInput),
                               imageTexel(page, x: tx1, y: ty0, premultiplied: pm, srgbBlend: srgbBlend, primaries: primaries, linearInput: linearInput), fx)
                let bottom = mix4(imageTexel(page, x: tx0, y: ty1, premultiplied: pm, srgbBlend: srgbBlend, primaries: primaries, linearInput: linearInput),
                                  imageTexel(page, x: tx1, y: ty1, premultiplied: pm, srgbBlend: srgbBlend, primaries: primaries, linearInput: linearInput), fx)
                c = mix4(top, bottom, fy)
            }
        } else {
            c = .zero
        }
        let cov = clamp01(0.5 - d)
        if tinted { return i.fill * (c.w * cov) }
        let media = flags & IMAGE_FLAG_INVERT != 0 ? RefShader.invertImage(c, srgbBlend: srgbBlend) : c
        return media * (i.fill.w * cov)
    }
}
