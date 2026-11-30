import Foundation
import Rune

/// Flattens translucent stroke and arrowhead inks against the fills beneath them
/// so overlapping segments and joints do not double-blend (`rune_mermaid::ink`).
enum InkFlattener {
    private struct Area {
        let at: Int
        let bounds: (Float, Float, Float, Float)
        let points: [Vec2]
        let color: Color
    }

    private struct Backdrop {
        let areas: [Area]
        let surface: Color
        let yMin: Float
        let yMax: Float
        let invStrip: Float
        let strips: [[Int]]

        init(areas: [Area], surface: Color) {
            self.areas = areas
            self.surface = surface
            var yMin = Float.greatestFiniteMagnitude
            var yMax = -Float.greatestFiniteMagnitude
            for a in areas {
                if a.bounds.1.isFinite && a.bounds.3.isFinite {
                    yMin = min(yMin, a.bounds.1)
                    yMax = max(yMax, a.bounds.3)
                }
            }
            if areas.count < 16 || yMin > yMax {
                self.yMin = 0.0
                self.yMax = 0.0
                self.invStrip = 0.0
                self.strips = []
                return
            }
            let span = max(yMax - yMin, 1.0)
            let count = min(max(Int(ceilf(span / 128.0)), 1), 128)
            let invStrip = Float(count) / span
            var strips: [[Int]] = Array(repeating: [], count: count)
            for (idx, a) in areas.enumerated() {
                if !a.bounds.1.isFinite || !a.bounds.3.isFinite { continue }
                let s0 = min(max(Int(floorf((a.bounds.1 - yMin) * invStrip)), 0), count - 1)
                let s1 = min(max(Int(floorf((a.bounds.3 - yMin) * invStrip)), 0), count - 1)
                for s in s0...s1 {
                    strips[s].append(idx)
                }
            }
            self.yMin = yMin
            self.yMax = yMax
            self.invStrip = invStrip
            self.strips = strips
        }

        func flattenOp(_ op: CanvasOp, at: Int, inks: [Color]) -> CanvasOp {
            switch op {
            case let .stroke(points, closed, width, roundCap, color) where InkFlattener.isTranslucent(color):
                let p = closed ? InkFlattener.centroid(of: points) : InkFlattener.midpoint(of: points)
                let own = closed ? points : nil
                let bg = under(p, at: at, own: own)
                return .stroke(points: points, closed: closed, width: width, roundCap: roundCap, color: InkFlattener.over(color, bg))
            case let .fill(points, color) where inks.contains(color):
                let bg = under(InkFlattener.centroid(of: points), at: at, own: nil)
                return .fill(points: points, color: InkFlattener.over(color, bg))
            default:
                return op
            }
        }

        func under(_ p: Vec2, at: Int, own: [Vec2]?) -> Color {
            if strips.isEmpty {
                var result = surface
                for a in areas {
                    if a.at >= at { break }
                    if let own, own == a.points { continue }
                    if InkFlattener.inside(p, bounds: a.bounds, points: a.points) {
                        result = InkFlattener.over(a.color, result)
                    }
                }
                return result
            }
            if !p.y.isFinite || p.y < yMin || p.y > yMax {
                return surface
            }
            let s = min(max(Int(floorf((p.y - yMin) * invStrip)), 0), strips.count - 1)
            var result = surface
            for idx in strips[s] {
                let a = areas[idx]
                if a.at >= at { break }
                if let own, own == a.points { continue }
                if InkFlattener.inside(p, bounds: a.bounds, points: a.points) {
                    result = InkFlattener.over(a.color, result)
                }
            }
            return result
        }
    }

    static func flatten(ops: inout [CanvasOp], traces: inout [HoverTrace], surface: Color) {
        var inks: [Color] = []
        for op in ops {
            if case let .stroke(_, _, _, _, color) = op, isTranslucent(color), !inks.contains(color) {
                inks.append(color)
            }
        }
        for trace in traces {
            for op in trace.ops {
                if case let .stroke(_, _, _, _, color) = op, isTranslucent(color), !inks.contains(color) {
                    inks.append(color)
                }
            }
        }
        guard !inks.isEmpty else { return }

        var areas: [Area] = []
        for (i, op) in ops.enumerated() {
            if case let .fill(points, color) = op, !inks.contains(color) {
                areas.append(Area(at: i, bounds: bounds(of: points), points: points, color: color))
            }
        }

        let backdrop = Backdrop(areas: areas, surface: surface)
        let n = ops.count
        for i in ops.indices {
            ops[i] = backdrop.flattenOp(ops[i], at: i, inks: inks)
        }
        for ti in traces.indices {
            for oi in traces[ti].ops.indices {
                traces[ti].ops[oi] = backdrop.flattenOp(traces[ti].ops[oi], at: n, inks: inks)
            }
        }
    }

    private static func isTranslucent(_ c: Color) -> Bool {
        c.a > 0.0 && c.a < 1.0
    }

    /// `top` over `bottom`, blended in sRGB-encoded values.
    static func over(_ top: Color, _ bottom: Color) -> Color {
        let a = top.a + bottom.a * (1.0 - top.a)
        if a <= 1e-6 { return .transparent }
        func mixChannel(_ t: Float, _ b: Float) -> Float {
            dec((enc(t) * top.a + enc(b) * bottom.a * (1.0 - top.a)) / a)
        }
        return Color(
            r: mixChannel(top.r, bottom.r),
            g: mixChannel(top.g, bottom.g),
            b: mixChannel(top.b, bottom.b),
            a: a
        )
    }

    static func enc(_ c: Float) -> Float {
        MotionColor.srgbEncode(min(max(c, 0.0), 1.0))
    }

    static func dec(_ c: Float) -> Float {
        MotionColor.srgbDecode(min(max(c, 0.0), 1.0))
    }

    private static func bounds(of points: [Vec2]) -> (Float, Float, Float, Float) {
        var x0 = Float.greatestFiniteMagnitude
        var y0 = Float.greatestFiniteMagnitude
        var x1 = -Float.greatestFiniteMagnitude
        var y1 = -Float.greatestFiniteMagnitude
        for p in points {
            x0 = min(x0, p.x)
            y0 = min(y0, p.y)
            x1 = max(x1, p.x)
            y1 = max(y1, p.y)
        }
        return (x0, y0, x1, y1)
    }

    private static func centroid(of points: [Vec2]) -> Vec2 {
        let n = Float(max(points.count, 1))
        var sx: Float = 0
        var sy: Float = 0
        for p in points {
            sx += p.x
            sy += p.y
        }
        return Vec2(sx / n, sy / n)
    }

    private static func midpoint(of points: [Vec2]) -> Vec2 {
        guard !points.isEmpty else { return .zero }
        let i = points.count / 2
        if points.count % 2 == 0 {
            return CanvasMath.lerp(points[i - 1], points[i], 0.5)
        }
        return points[i]
    }

    private static func inside(_ p: Vec2, bounds b: (Float, Float, Float, Float), points: [Vec2]) -> Bool {
        if p.x < b.0 || p.x > b.2 || p.y < b.1 || p.y > b.3 || points.isEmpty {
            return false
        }
        var odd = false
        var j = points.count - 1
        for i in 0..<points.count {
            let a = points[i]
            let c = points[j]
            if (a.y > p.y) != (c.y > p.y),
               p.x < (c.x - a.x) * (p.y - a.y) / (c.y - a.y) + a.x {
                odd.toggle()
            }
            j = i
        }
        return odd
    }
}
