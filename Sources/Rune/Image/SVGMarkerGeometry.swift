import Foundation
#if os(Android)
import Android
#endif

/// Marker orientation follows path tangents. At a corner the bisector uses
/// angles, so changing the incoming segment's length cannot rotate a marker.
internal struct SVGMarkerVertex {
    let point: GPoint
    var incoming: Float?
    var outgoing: Float?
    var closes = false
    var curve = false

    private static func direction(_ from: GPoint, _ to: GPoint) -> Float {
        let value = atan2(to.y - from.y, to.x - from.x)
        guard value.isFinite else { return 0 }
        return value < 0 ? value + 2 * .pi : value
    }

    private static func bisect(_ a: Float, _ b: Float) -> Float {
        let half = (b - a) / 2
        return a + half - (abs(half) > .pi / 2 ? .pi : 0)
    }

    static func collect(_ path: String, includeMiddle: Bool) throws -> [Self] {
        var vertices: [Self] = []
        var start: GPoint?
        // Without a middle marker only the beginning and most recent
        // vertex are needed, regardless of the path length.
        func append(_ vertex: Self) {
            if !includeMiddle && vertices.count == 2 { vertices[1] = vertex }
            else { vertices.append(vertex) }
        }
        for segment in GSVGPathParser.parse(path) {
            guard vertices.count < ImageSVGSecurity.maxSVGNodes else {
                throw ImageLoadError("SVG marker path exceeds maximum vertex count")
            }
            if case .move(let p) = segment {
                start = p
                append(.init(point: p))
                continue
            }
            guard let previous = vertices.last else { continue }
            let end: GPoint
            let incoming: Float, outgoing: Float
            var curve = false, closes = false
            let prior = previous.point
            switch segment {
            case .move: continue
            case .line(let point):
                end = point
                incoming = direction(prior, point)
                outgoing = incoming
            case .close:
                guard let start else { continue }
                end = start
                outgoing = direction(prior, start)
                incoming = previous.curve ? bisect(previous.incoming ?? outgoing, outgoing) : outgoing
                closes = true
            case .quad(let control, let point), .conic(let control, let point, _):
                end = point
                outgoing = direction(prior, control == prior ? point : control)
                incoming = direction(control == point ? prior : control, point)
                curve = true
            case .cubic(let first, let second, let point):
                end = point
                outgoing = direction(prior, first == prior ? point : first)
                let control = second == point ? (first == point ? prior : first) : second
                incoming = direction(control, point)
                curve = true
            }
            vertices[vertices.count - 1].outgoing = outgoing
            append(.init(point: end, incoming: incoming, closes: closes, curve: curve))
        }
        return vertices
    }

    func angle(_ value: String?, first: Bool, last: Bool) -> Float {
        guard let value else { return 0 }
        if value == "auto" || value == "auto-start-reverse" {
            if first { return (outgoing ?? 0) + (value == "auto-start-reverse" ? .pi : 0) }
            if last { return incoming ?? 0 }
            guard let outgoing else { return 0 }
            return incoming.map { Self.bisect($0, outgoing) } ?? outgoing
        }
        let suffixes: [(String, Float)] = [("grad", .pi / 200), ("rad", 1), ("turn", 2 * .pi), ("deg", .pi / 180)]
        let suffix = suffixes.first { value.hasSuffix($0.0) }
        return SVGImageRenderer.numeric(String(value.dropLast(suffix?.0.count ?? 0))) * (suffix?.1 ?? .pi / 180)
    }
}
