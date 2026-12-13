#if !os(WASI) || !RUNE_BROWSER_ASSETS
import Rune

/// Ordering of endpoints that share a node face. A short branch can
/// depart more steeply than a longer one ending farther across the diagram.
enum MermaidFan {
    struct Endpoint {
        var node: Int
        var side: Int
        var portX: Float
        var departure: Vec2
        var edge: Int
        var which: Int
    }

    /// Skip collinear bends and label splices. A fully straight edge uses
    /// its opposite endpoint for the distance along the rank axis.
    static func departure(_ anchors: [Vec2], fromStart: Bool) -> Vec2 {
        let port = anchors[fromStart ? 0 : anchors.count - 1]
        let target: Vec2
        if fromStart {
            target = anchors.dropFirst().first { abs($0.x - port.x) >= 0.5 } ?? anchors[anchors.count - 1]
        } else {
            target = anchors.dropLast().last { abs($0.x - port.x) >= 0.5 } ?? anchors[0]
        }
        return Vec2(target.x, max(0.001, abs(target.y - port.y)))
    }

    static func spread(group: [Endpoint], center c: Float, reach: Float) -> [Float] {
        guard !group.isEmpty else { return [] }
        var order = Array(0..<group.count)
        var runs: [Range<Int>] = []
        for k in 0..<group.count {
            if let last = runs.last, group[k].portX - group[k - 1].portX < RouteConstants.portGap {
                runs[runs.count - 1] = last.lowerBound..<(k + 1)
            } else {
                runs.append(k..<(k + 1))
            }
        }
        var xs = Array(repeating: Float(0), count: group.count)
        for r in runs {
            let mid = group[r].reduce(Float(0)) { $0 + $1.portX } / Float(r.count)
            func slope(_ i: Int) -> Float {
                (group[i].departure.x - mid) / group[i].departure.y
            }
            order[r].sort { a, b in
                if slope(a) != slope(b) { return slope(a) < slope(b) }
                if group[a].portX != group[b].portX { return group[a].portX < group[b].portX }
                return group[a].edge < group[b].edge
            }
            for (n, k) in r.enumerated() {
                xs[k] = mid + (Float(n) - Float(r.count - 1) * 0.5) * RouteConstants.portGap
            }
        }
        for k in 1..<xs.count {
            xs[k] = max(xs[k], xs[k - 1] + RouteConstants.portGap)
        }
        let lo = c - reach, hi = c + reach
        let span = xs[xs.count - 1] - xs[0]
        if span > hi - lo {
            let n = Float(max(xs.count - 1, 1))
            for k in 0..<xs.count {
                xs[k] = lo + (hi - lo) * Float(k) / n
            }
        } else {
            let shift = max(lo - xs[0], 0.0) + min(hi - xs[xs.count - 1], 0.0)
            for k in 0..<xs.count {
                xs[k] += shift
            }
        }
        var out = Array(repeating: Float(0), count: group.count)
        for (k, g) in order.enumerated() {
            out[g] = xs[k]
        }
        return out
    }
}
#endif
