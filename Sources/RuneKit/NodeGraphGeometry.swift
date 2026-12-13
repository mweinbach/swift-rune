#if !RuneKitCoreOnly || RuneKitNodeGraph
import Foundation
import Rune

public func snapPoint(_ point: Vec2, spacing: Float?) -> Vec2 {
    guard let step = spacing, step.isFinite, step > 0 else { return Vec2(point.x + 0, point.y + 0) }
    return Vec2((point.x / step).rounded() * step + 0, (point.y / step).rounded() * step + 0)
}

public func normalizeRect(_ a: Vec2, _ b: Vec2) -> [Float] {
    [min(a.x, b.x), min(a.y, b.y), abs(a.x - b.x), abs(a.y - b.y)]
}

public func rectsIntersect(_ a: [Float], _ b: [Float]) -> Bool {
    a.count == 4 && b.count == 4 &&
    a[0] <= b[0] + b[2] && a[0] + a[2] >= b[0] &&
    a[1] <= b[1] + b[3] && a[1] + a[3] >= b[1]
}

extension PortSide {
    var opposite: Self {
        switch self {
        case .left: .right
        case .right: .left
        case .top: .bottom
        case .bottom: .top
        }
    }

    fileprivate var horizontal: Bool { self == .left || self == .right }

    fileprivate func extending(_ p: Vec2, by length: Float) -> Vec2 {
        let n = outwardNormal
        return Vec2(p.x + length * n.x, p.y + length * n.y)
    }
}

/// Explicit port offsets are independent of automatically spaced ports.
/// On taller cards the automatic vertical lane leaves room for a title.
public func portLocalAnchor(_ node: GraphNode, _ portID: GraphPortId) -> Vec2? {
    guard let port = node.findPort(portID) else { return nil }
    let size = node.size
    let fraction: Float
    if let offset = port.offset {
        fraction = min(1, max(0, offset))
    } else {
        var count = 0
        var index = 0
        for other in node.ports where other.side == port.side && other.offset == nil {
            if other.id == portID { index = count }
            count += 1
        }
        let raw = Float(index + 1) / Float(count + 1)
        if port.side.horizontal && size.y >= 72 {
            let top = 36 / size.y
            let span = max(0.15, 1 - top - 10 / size.y)
            fraction = min(0.92, max(0.08, top + raw * span))
        } else {
            fraction = raw
        }
    }
    switch port.side {
    case .left: return Vec2(0, size.y * fraction)
    case .right: return Vec2(size.x, size.y * fraction)
    case .top: return Vec2(size.x * fraction, 0)
    case .bottom: return Vec2(size.x * fraction, size.y)
    }
}

public func cubicBezierControls(
    _ from: Vec2, _ fromSide: PortSide, _ to: Vec2, _ toSide: PortSide
) -> (Vec2, Vec2) {
    let distance = hypotf(to.x - from.x, to.y - from.y)
    let handle = min(180, max(32, distance * 0.45))
    return (fromSide.extending(from, by: handle), toSide.extending(to, by: handle))
}

public func evalCubic(_ p0: Vec2, _ c1: Vec2, _ c2: Vec2, _ p3: Vec2, _ t: Float) -> Vec2 {
    let u = 1 - t
    let a = u * u * u
    let b = 3 * u * u * t
    let c = 3 * u * t * t
    let d = t * t * t
    return Vec2(a * p0.x + b * c1.x + c * c2.x + d * p3.x,
                a * p0.y + b * c1.y + c * c2.y + d * p3.y)
}

/// The largest orthogonal route uses six points. Keep these inline through
/// hit testing and culling so even edges outside the viewport cost no array.
private struct StepRoute {
    let points: InlineArray<6, Vec2>
    let count: Int

    init(_ from: Vec2, _ fromSide: PortSide, _ to: Vec2, _ toSide: PortSide) {
        let stub: Float = 20
        let a = fromSide.extending(from, by: stub)
        let b = toSide.extending(to, by: stub)
        let x = (a.x + b.x) * 0.5
        let y = (a.y + b.y) * 0.5
        switch (fromSide.horizontal, toSide.horizontal) {
        case (true, true):
            if (to.x - from.x) * fromSide.outwardNormal.x >= 2 * stub {
                points = [from, Vec2(x, from.y), Vec2(x, to.y), to, .zero, .zero]
                count = 4
            } else {
                points = [from, a, Vec2(a.x, y), Vec2(b.x, y), b, to]
                count = 6
            }
        case (false, false):
            if (to.y - from.y) * fromSide.outwardNormal.y >= 2 * stub {
                points = [from, Vec2(from.x, y), Vec2(to.x, y), to, .zero, .zero]
                count = 4
            } else {
                points = [from, a, Vec2(x, a.y), Vec2(x, b.y), b, to]
                count = 6
            }
        case (let horizontal, _):
            let corner = horizontal ? Vec2(b.x, a.y) : Vec2(a.x, b.y)
            points = [from, a, corner, b, to, .zero]
            count = 5
        }
    }

    func midpoint() -> Vec2 {
        var length: Float = 0
        for i in 1..<count {
            let a = points[i - 1], b = points[i]
            length += hypotf(b.x - a.x, b.y - a.y)
        }
        guard length > Float.ulpOfOne else { return points[0] }
        var walked: Float = 0
        for i in 1..<count {
            let a = points[i - 1], b = points[i]
            let segment = hypotf(b.x - a.x, b.y - a.y)
            if walked + segment >= length * 0.5 && segment > Float.ulpOfOne {
                let t = (length * 0.5 - walked) / segment
                return Vec2(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)
            }
            walked += segment
        }
        return points[count - 1]
    }
}

public func stepEdgePoints(_ from: Vec2, _ fromSide: PortSide, _ to: Vec2, _ toSide: PortSide) -> [Vec2] {
    let route = StepRoute(from, fromSide, to, toSide)
    return (0..<route.count).map { route.points[$0] }
}

public func edgePath(_ style: EdgeStyle, _ from: Vec2, _ fromSide: PortSide, _ to: Vec2, _ toSide: PortSide) -> Path {
    projectedEdgePath(style, from, fromSide, to, toSide) { $0 }
}

/// Route in world space first. Offsets and Bézier handles must scale with the
/// graph so the displayed wire follows its world-space hit target.
func projectedEdgePath(
    _ style: EdgeStyle, _ from: Vec2, _ fromSide: PortSide, _ to: Vec2, _ toSide: PortSide,
    project: (Vec2) -> Vec2
) -> Path {
    var path = Path().moveTo(project(from))
    switch style {
    case .straight:
        return path.lineTo(project(to))
    case .bezier:
        let (a, b) = cubicBezierControls(from, fromSide, to, toSide)
        return path.cubicTo(project(a), project(b), project(to))
    case .step:
        let route = StepRoute(from, fromSide, to, toSide)
        for i in 1..<route.count { path = path.lineTo(project(route.points[i])) }
        return path
    }
}

public func edgeMidpoint(
    _ style: EdgeStyle, _ from: Vec2, _ fromSide: PortSide, _ to: Vec2, _ toSide: PortSide
) -> Vec2 {
    switch style {
    case .bezier:
        let (a, b) = cubicBezierControls(from, fromSide, to, toSide)
        return evalCubic(from, a, b, to, 0.5)
    case .straight:
        return Vec2((from.x + to.x) * 0.5, (from.y + to.y) * 0.5)
    case .step:
        return StepRoute(from, fromSide, to, toSide).midpoint()
    }
}

public func distanceToSegment(_ point: Vec2, _ a: Vec2, _ b: Vec2) -> Float {
    let dx = b.x - a.x, dy = b.y - a.y
    let length = dx * dx + dy * dy
    let x = point.x - a.x, y = point.y - a.y
    if length <= Float.ulpOfOne { return hypotf(x, y) }
    let t = min(1, max(0, (x * dx + y * dy) / length))
    return hypotf(point.x - (a.x + dx * t), point.y - (a.y + dy * t))
}

public func distanceToEdge(
    _ point: Vec2, _ style: EdgeStyle, _ from: Vec2, _ fromSide: PortSide, _ to: Vec2, _ toSide: PortSide
) -> Float {
    var result = Float.infinity
    switch style {
    case .straight: return distanceToSegment(point, from, to)
    case .step:
        let route = StepRoute(from, fromSide, to, toSide)
        for i in 1..<route.count {
            result = min(result, distanceToSegment(point, route.points[i - 1], route.points[i]))
        }
    case .bezier:
        let (a, b) = cubicBezierControls(from, fromSide, to, toSide)
        var previous = from
        let samples = 24
        for i in 1...samples {
            let next = evalCubic(from, a, b, to, Float(i) / Float(samples))
            result = min(result, distanceToSegment(point, previous, next))
            previous = next
        }
    }
    return result
}

func edgeBounds(
    _ style: EdgeStyle, _ from: Vec2, _ fromSide: PortSide, _ to: Vec2, _ toSide: PortSide, pad: Float
) -> [Float] {
    var lo = Vec2(min(from.x, to.x), min(from.y, to.y))
    var hi = Vec2(max(from.x, to.x), max(from.y, to.y))
    func include(_ p: Vec2) {
        lo.x = min(lo.x, p.x)
        lo.y = min(lo.y, p.y)
        hi.x = max(hi.x, p.x)
        hi.y = max(hi.y, p.y)
    }
    switch style {
    case .straight: break
    case .bezier:
        let (a, b) = cubicBezierControls(from, fromSide, to, toSide)
        include(a)
        include(b)
    case .step:
        let route = StepRoute(from, fromSide, to, toSide)
        for i in 1..<(route.count - 1) { include(route.points[i]) }
    }
    return [lo.x - pad, lo.y - pad, hi.x - lo.x + 2 * pad, hi.y - lo.y + 2 * pad]
}
#endif
