import Foundation

extension SVGImageRenderer {
    /// The document size and object-bounding-box effects depend on curve
    /// extrema. Control points alone can be far outside the painted path.
    static func pathBounds(_ path: [GEl], transform: GTransform = .identity) -> GRect? {
        let identity = transform.isIdentity
        func map(_ point: GPoint) -> GPoint { identity ? point : transform.transformPoint(point) }
        var low = GPoint(x: .infinity, y: .infinity)
        var high = GPoint(x: -.infinity, y: -.infinity)
        var roots = [Float](repeating: 0, count: 2)
        var start = GPoint.zero
        var point = GPoint.zero
        func include(_ p: GPoint) {
            low.x = min(p.x, low.x)
            low.y = min(p.y, low.y)
            high.x = max(p.x, high.x)
            high.y = max(p.y, high.y)
        }
        func quadratic(_ control: GPoint, _ end: GPoint, _ weight: Float) {
            // The derivative of a rational quadratic has a quadratic
            // numerator. Setting the weight to one gives a regular Bézier.
            let d = end - point
            let c = (control - point) * weight
            let b = d - c * 2
            let a = d * (weight - 1)
            for x in [true, false] {
                let count = GPathGeometry.findUnitQuadRoots(
                    a: x ? a.x : a.y, b: x ? b.x : b.y, c: x ? c.x : c.y, roots: &roots
                )
                for index in 0..<count {
                    let t = roots[index]
                    let s = 1 - t
                    let mid = 2 * weight * t * s
                    let value = point * (s * s) + control * mid + end * (t * t)
                    include(value * (1 / (s * s + mid + t * t)))
                }
            }
            point = end
        }
        for element in path {
            switch element {
            case .move(let p):
                point = map(p)
                start = point
            case .line(let p):
                point = map(p)
            case .quad(let p, let end):
                quadratic(map(p), map(end), 1)
            case .conic(let p, let end, let weight):
                quadratic(map(p), map(end), weight)
            case .cubic(let p1, let p2, let p3):
                let first = map(p1), second = map(p2), end = map(p3)
                let a = end - point + (first - second) * 3
                let b = (point - first * 2 + second) * 2
                let c = first - point
                for x in [true, false] {
                    let count = GPathGeometry.findUnitQuadRoots(
                        a: x ? a.x : a.y, b: x ? b.x : b.y, c: x ? c.x : c.y, roots: &roots
                    )
                    for index in 0..<count {
                        include(GPathGeometry.evalCubicPosAt(point, first, second, end, t: roots[index]))
                    }
                }
                point = end
            case .close:
                point = start
            }
            include(point)
        }
        return .fromLTRB(low.x, low.y, high.x, high.y)
    }
}
