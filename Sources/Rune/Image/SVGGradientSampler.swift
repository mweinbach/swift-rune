import Foundation
#if os(Android)
import Android
#endif

/// Resolve the SVG paint transform once per shape. Coordinates are evaluated at pixel centers,
/// including when a non-square object bounding box turns a radial gradient into an ellipse.
internal struct SVGGradientSampler {
    enum Spread: String, Sendable {
        case pad, `repeat`, reflect

        func offset(_ value: Float) -> Float {
            guard value.isFinite else { return 1 }
            switch self {
            case .pad: return min(1, max(0, value))
            case .repeat: return value - value.rounded(.down)
            case .reflect:
                let period = abs(value).truncatingRemainder(dividingBy: 2)
                return min(period, 2 - period)
            }
        }
    }

    struct Radial: Sendable, Equatable {
        let center: GPoint
        let radius: Float
        let focus: GPoint
        let innerRadius: Float
    }

    private enum Coordinates {
        case constant
        case linear(step: GPoint, bias: Float)
        case radial(inverse: GTransform, centers: GPoint, inner: Float, reciprocal: Float)
    }

    private let coordinates: Coordinates
    private let spread: Spread
    private let stops: [(Float, SIMD4<Float>)]

    init(_ gradient: SVGIconRenderer.LinearGradient, stops: [(Float, SIMD4<Float>)],
         bounds: GRect, transform: GTransform) {
        self.stops = stops
        self.spread = gradient.spread
        let t = gradient.transform
        guard stops.count > 1, t.count == 6 else { coordinates = .constant; return }
        var ctm = GTransform(xx: t[0], xy: t[1], yx: t[2], yy: t[3], tx: t[4], ty: t[5])
        if !gradient.usesUserSpace {
            let box = GTransform(xx: bounds.width, xy: 0, yx: 0, yy: bounds.height, tx: bounds.left, ty: bounds.top)
            ctm = .then(ctm, box)
        }
        ctm = .then(ctm, transform)
        let determinant = ctm.xx * ctm.yy - ctm.xy * ctm.yx
        if let radial = gradient.radial {
            let radius = radial.radius
            let scale = determinant * radius
            guard radius > 0, radius > radial.innerRadius, scale.isFinite, scale != 0 else {
                coordinates = .constant
                return
            }
            // Work in units of the outer circle's radius. Keep the focal circle inside the
            // outer circle so each ray intersects the outer circumference exactly once.
            let inner = max(0, radial.innerRadius) / radius
            let change = 1 - inner
            var centers = (radial.center - radial.focus) * (1 / radius)
            let distance = hypot(centers.x, centers.y)
            if distance >= change { centers = centers * (0.999 * change / distance) }
            let divisor = change * change - centers.lengthSqd
            guard divisor.isFinite, divisor > 0 else { coordinates = .constant; return }
            var inverse = GTransform(xx: ctm.yy / scale, xy: -ctm.xy / scale,
                                     yx: -ctm.yx / scale, yy: ctm.xx / scale, tx: 0, ty: 0)
            let origin = inverse.transformPoint(GPoint(x: ctm.tx, y: ctm.ty))
            inverse.tx = centers.x - radial.center.x / radius - origin.x
            inverse.ty = centers.y - radial.center.y / radius - origin.y
            coordinates = .radial(inverse: inverse, centers: centers, inner: inner, reciprocal: 1 / divisor)
        } else {
            let direction = GPoint(x: gradient.x2 - gradient.x1, y: gradient.y2 - gradient.y1)
            let divisor = determinant * direction.lengthSqd
            guard divisor.isFinite, divisor != 0 else { coordinates = .constant; return }
            let step = GPoint(x: (ctm.yy * direction.x - ctm.xy * direction.y) / divisor,
                              y: (ctm.xx * direction.y - ctm.yx * direction.x) / divisor)
            let start = ctm.transformPoint(GPoint(x: gradient.x1, y: gradient.y1))
            coordinates = .linear(step: step, bias: -start.dot(step))
        }
    }

    func sample(index: Int, width: Int) -> SIMD4<Float> {
        let point = GPoint(x: Float(index % width) + 0.5, y: Float(index / width) + 0.5)
        let fraction: Float
        switch coordinates {
        case .constant: return stops[stops.count - 1].1
        case .linear(let step, let bias): fraction = point.dot(step) + bias
        case .radial(let inverse, let centers, let inner, let reciprocal):
            // Solve |point - t * centers|² = (inner + t * (1 - inner))² for the outer root.
            let q = inverse.transformPoint(point)
            let b = q.dot(centers) + inner * (1 - inner)
            let c = q.lengthSqd - inner * inner
            fraction = (sqrt(max(0, b * b + c / reciprocal)) - b) * reciprocal
        }
        let location = spread.offset(fraction)
        // Search for the first stop strictly after the sample. Equal offsets form hard color edges.
        var lower = 0, upper = stops.count
        while lower < upper {
            let mid = lower + (upper - lower) / 2
            if location < stops[mid].0 { upper = mid }
            else { lower = mid + 1 }
        }
        guard lower > 0 else { return stops[0].1 }
        let previous = stops[lower - 1]
        guard lower < stops.count else { return previous.1 }
        let next = stops[lower]
        let alpha = (location - previous.0) / (next.0 - previous.0)
        return previous.1 + (next.1 - previous.1) * alpha
    }
}
