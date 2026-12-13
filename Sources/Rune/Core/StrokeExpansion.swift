import Foundation
import RuneMotion

public typealias ExpandedTriangles = (vertices: [Vec2], triangles: [ShapeTriangulate.Triangle])

/// Expand a stroke into a non-overlapping mesh. Mask bits 0, 1 and 2
/// mark the triangle's exposed AB, BC and CA edges respectively.
public func expandStroke(_ points: [Vec2], closed: Bool = false, width: Float, style: StrokeStyle) -> ExpandedTriangles {
    var vertices: [Vec2] = []
    var triangles: [ShapeTriangulate.Triangle] = []
    expandStrokeInto(points, closed: closed, width: width, style: style, vertices: &vertices, triangles: &triangles)
    return (vertices, triangles)
}

public func expandStrokeInto(
    _ points: [Vec2], closed: Bool = false, width: Float, style: StrokeStyle,
    vertices: inout [Vec2], triangles: inout [ShapeTriangulate.Triangle]
) {
    _ = expandStrokeWithMode(points, closed: closed, width: width, style: style,
                             vertices: &vertices, triangles: &triangles)
}

enum StrokeExpansionMode: Equatable {
    case empty, direct, hybrid(directSegments: Int, patchSegments: Int), planar
}

func expandStrokeWithMode(
    _ points: [Vec2], closed: Bool, width: Float, style: StrokeStyle,
    vertices: inout [Vec2], triangles: inout [ShapeTriangulate.Triangle]
) -> StrokeExpansionMode {
    vertices.removeAll(keepingCapacity: true)
    triangles.removeAll(keepingCapacity: true)
    guard points.count >= 2, width > 0, width <= StrokeStyle.maxWidth else { return .empty }
    var minX = Float.infinity, maxX = -Float.infinity
    var minY = Float.infinity, maxY = -Float.infinity
    for p in points {
        guard abs(p.x) <= StrokeStyle.maxCoordinate, abs(p.y) <= StrokeStyle.maxCoordinate else { return .empty }
        minX = min(minX, p.x)
        maxX = max(maxX, p.x)
        minY = min(minY, p.y)
        maxY = max(maxY, p.y)
    }
    let w = Double(maxX) - Double(minX), h = Double(maxY) - Double(minY)
    guard max(w, h) <= Double(StrokeStyle.maxSpan) else { return .empty }
    let expansion = StrokeExpansion(
        anchor: SIMD2(Double(minX) + w / 2, Double(minY) + h / 2),
        radius: Double(width) * 0.5, style: style
    )
    return StrokeExpansionScratch.withScratch { scratch in
        expansion.append(points, closed: closed, vertices: &vertices, triangles: &triangles, scratch: scratch)
    }
}

struct StrokeExpansion {
    typealias Point = SIMD2<Double>
    typealias Triangle = ShapeTriangulate.Triangle
    let anchor: Point
    let radius: Double
    let style: StrokeStyle
    static let epsilon = 1e-9

    @inline(__always)
    func world(_ p: Point) -> Vec2 {
        let v = anchor + p
        return Vec2(Float(v.x), Float(v.y))
    }

    @inline(__always)
    static func cross(_ a: Point, _ b: Point) -> Double { a.x * b.y - a.y * b.x }

    @inline(__always)
    static func dot(_ a: Point, _ b: Point) -> Double { a.x * b.x + a.y * b.y }

    @inline(__always)
    static func right(_ v: Point) -> Point { Point(v.y, -v.x) }

    func append(
        _ points: [Vec2], closed: Bool, vertices: inout [Vec2], triangles: inout [Triangle],
        scratch: StrokeExpansionScratch
    ) -> StrokeExpansionMode {
        scratch.local.reserveCapacity(points.count)
        for point in points { scratch.local.append(Point(Double(point.x), Double(point.y)) - anchor) }
        let pieces = Self.dashPieces(scratch.local, closed: closed, style: style, scratch: scratch)
        let squarePad = sqrt(2.0)
        let joinPad = style.join == .miter ? max(Double(style.miterLimit), squarePad) : (style.cap == .square ? squarePad : 1)
        let maxValue = max(abs(anchor.x), abs(anchor.y)) + Double(StrokeStyle.maxSpan) * 0.5 + radius * joinPad
        let pad = radius * joinPad + 0.001 + Double(Float(maxValue).ulp)
        var mode = StrokeExpansionMode.direct
        for group in Self.clusters(pieces, pad: pad) {
            var contours: [[Vec2]] = []
            for index in group {
                var piece = pieces[index]
                clean(piece.points, closed: piece.closed, into: &scratch.clean)
                piece.points = scratch.clean
                if group.count == 1 {
                    buildRibbon(piece, direct: true, startCut: nil, endCut: nil,
                                lengths: &scratch.lengths, directions: &scratch.directions, band: &scratch.ribbon)
                    if scratch.ribbon.appendSimple(vertices: &vertices, triangles: &triangles, scratch: scratch) {
                        continue
                    }
                    if let repaired = hybrid(piece, padScale: joinPad) {
                        let base = vertices.count
                        vertices.append(contentsOf: repaired.vertices)
                        if base == 0 {
                            triangles.append(contentsOf: repaired.triangles)
                        } else {
                            for (indices, mask) in repaired.triangles {
                                triangles.append((indices.map { $0 + base }, mask))
                            }
                        }
                        if mode != .planar { mode = repaired.mode }
                        continue
                    }
                }
                contours.append(contentsOf: ribbon(piece, direct: false).contours)
            }
            guard !contours.isEmpty else { continue }
            // A projected crossing or several overlapping dashes must be unioned
            // before alpha blending. Run winding resolution on Float world vertices
            // so that edges coincident after conversion share the same topology.
            mode = .planar
            let mesh = triangulateSnapped(contours)
            let base = vertices.count
            vertices.append(contentsOf: mesh.vertices)
            for (indices, mask) in mesh.triangles {
                let a = mesh.vertices[indices[0]], b = mesh.vertices[indices[1]], c = mesh.vertices[indices[2]]
                guard Self.area(a, b, c) != 0 else { continue }
                triangles.append((indices.map { $0 + base }, mask))
            }
        }
        return triangles.isEmpty ? .empty : mode
    }

    static func area(_ a: Vec2, _ b: Vec2, _ c: Vec2) -> Double {
        let ab = Point(Double(b.x) - Double(a.x), Double(b.y) - Double(a.y))
        let ac = Point(Double(c.x) - Double(a.x), Double(c.y) - Double(a.y))
        return cross(ab, ac)
    }

    private func arc(_ center: Point, from direction: Point, sweep: Double) -> [Vec2] {
        guard sweep > 0.0001 else { return [] }
        let stepAngle = 2 * acos(max(-1, min(1, 1 - 0.15 / radius)))
        let minimum = max(1, Int(ceil(sweep / (.pi * 0.25))))
        let maximum = min(64, max(minimum, Int(ceil(sweep * (32 / .pi)))))
        let steps = stepAngle > 0.0001 ? min(maximum, max(minimum, Int(ceil(sweep / stepAngle)))) : maximum
        return (1..<steps).map { i in
            let angle = sweep * Double(i) / Double(steps)
            return world(center + (direction * cos(angle) - Self.right(direction) * sin(angle)) * radius)
        }
    }

    private func dot(_ point: Point, direction: Point) -> Ribbon {
        var ribbon = Ribbon()
        switch style.cap {
        case .butt: break
        case .round:
            ribbon.right = [world(point + Point(radius, 0))] + arc(point, from: Point(1, 0), sweep: 2 * .pi)
        case .square:
            let d = direction * radius, r = Self.right(d)
            ribbon.right = [world(point + r - d), world(point + r + d), world(point - r + d), world(point - r - d)]
        }
        return ribbon
    }

    private func clean(_ points: [Point], closed: Bool, into result: inout [Point]) {
        result.removeAll(keepingCapacity: true)
        result.reserveCapacity(points.count)
        func collinear(_ a: Point, _ b: Point, _ c: Point) -> Bool {
            let u = b - a, v = c - b
            return abs(Self.cross(u, v)) <= 1e-12 && Self.dot(u, v) > 0
        }
        for p in points {
            if let last = result.last, Self.dot(p - last, p - last) <= Self.epsilon * Self.epsilon { continue }
            if result.count >= 2 && collinear(result[result.count - 2], result[result.count - 1], p) {
                result[result.count - 1] = p
            } else {
                result.append(p)
            }
        }
        if closed && result.count > 1 {
            if let last = result.last, Self.dot(last - result[0], last - result[0]) <= Self.epsilon * Self.epsilon {
                result.removeLast()
            }
            if result.count > 2, collinear(result[result.count - 2], result[result.count - 1], result[0]) {
                result.removeLast()
            }
            if result.count > 2, collinear(result[result.count - 1], result[0], result[1]) {
                result.removeFirst()
            }
        }
    }

    func ribbon(_ piece: Piece, direct: Bool, startCut: Cut? = nil, endCut: Cut? = nil) -> Ribbon {
        // The fallback path may need several bands at once to resolve overlaps.
        var lengths: [Double] = [], directions: [Point] = []
        var band = Ribbon()
        buildRibbon(piece, direct: direct, startCut: startCut, endCut: endCut,
                    lengths: &lengths, directions: &directions, band: &band)
        return band
    }

    private func buildRibbon(
        _ piece: Piece, direct: Bool, startCut: Cut?, endCut: Cut?,
        lengths: inout [Double], directions: inout [Point], band: inout Ribbon
    ) {
        let points = piece.points
        guard points.count >= 2 else { band = dot(points[0], direction: piece.direction); return }
        lengths.removeAll(keepingCapacity: true)
        directions.removeAll(keepingCapacity: true)
        let count = piece.closed ? points.count : points.count - 1
        lengths.reserveCapacity(count)
        directions.reserveCapacity(count)
        for i in 0..<count {
            let delta = points[(i + 1) % points.count] - points[i]
            let length = hypot(delta.x, delta.y)
            lengths.append(length)
            directions.append(delta / length)
        }
        band.reset()
        band.closed = piece.closed
        band.right.reserveCapacity(count)
        band.left.reserveCapacity(count)
        band.sections.reserveCapacity(count)

        func endpoint(_ point: Point, _ direction: Point, start: Bool) {
            if let cut = start ? startCut : endCut {
                band.add(right: [cut.right], left: [cut.left])
                return
            }
            let r = Self.right(direction)
            let extensionLength = style.cap == .square ? (start ? -radius : radius) : 0
            let p = point + direction * extensionLength
            band.add(right: [world(p + r * radius)], left: [world(p - r * radius)])
            if style.cap == .round {
                if start { band.startCap = arc(p, from: -r, sweep: .pi) }
                else { band.endCap = arc(p, from: r, sweep: .pi) }
            }
        }

        if !piece.closed { endpoint(points[0], directions[0], start: true) }
        for i in (piece.closed ? 0 : 1)..<count {
            let j = (i + count - 1) % count
            let point = points[i]
            let a = directions[j], b = directions[i]
            let cross = Self.cross(a, b), dot = Self.dot(a, b)
            let rightOuter = cross >= 0
            let n1 = rightOuter ? Self.right(a) : -Self.right(a)
            let n2 = rightOuter ? Self.right(b) : -Self.right(b)
            let denominator = 1 + dot
            let limit = Double(style.miterLimit)
            if dot > 0 && (abs(cross) <= Self.epsilon || (direct && radius * abs(cross) <= 1e-5)) {
                continue
            }

            var outer: [Vec2]
            var inner: [Vec2]
            if style.join == .miter && denominator > 1e-12 && denominator * limit * limit >= 2 {
                outer = [world(point + (n1 + n2) * (radius / denominator))]
            } else {
                outer = [world(point + n1 * radius)]
                if style.join == .round {
                    let sweep = atan2(abs(cross), dot)
                    if rightOuter {
                        outer += arc(point, from: n1, sweep: sweep)
                    } else {
                        outer += arc(point, from: n2, sweep: sweep).reversed()
                    }
                }
                outer.append(world(point + n2 * radius))
            }
            if denominator > 1e-12 && radius * abs(cross) / denominator < (direct ? 0.99 : 0.49) * min(lengths[i], lengths[j]) {
                inner = [world(point - (n1 + n2) * (radius / denominator))]
            } else {
                // Short or reversing segments form an overlap loop. Route the inner
                // edge through the pivot to preserve nonzero winding in that loop.
                inner = [world(point - n1 * radius), world(point), world(point - n2 * radius)]
                band.simple = false
            }
            band.add(right: rightOuter ? outer : inner, left: rightOuter ? inner : outer)
        }
        if !piece.closed { endpoint(points[points.count - 1], directions[count - 1], start: false) }
    }
}
