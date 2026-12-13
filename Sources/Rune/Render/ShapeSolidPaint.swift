import Foundation
import RuneMotion
import RuneRef

/// Solid geometry shared by shape fills, stroke expansions and turned box borders.
/// The scratch buffer belongs to the painting thread, never the retained frame.
enum ShapeSolidPaint {
    typealias Point = SIMD2<Float>
    typealias Triangle = ShapeTriangulate.Triangle
    typealias Emit = (Point, Point, Point, UInt32, SIMD4<Float>) -> Void
    static let maxRetainedVertices = 8_192

    private final class Scratch {
        var vertices = [Point]()
        var busy = false
    }
    private static let key = "rune.shape.solidVertices"

    static func withVertices<T>(_ body: (inout [Point]) throws -> T) rethrows -> T {
        let locals = RuneExecutionContext.locals
        let scratch: Scratch
        if let cached = locals[key] as? Scratch {
            if cached.busy {
                var temporary: [Point] = []
                return try body(&temporary)
            }
            scratch = cached
        } else {
            scratch = Scratch()
            locals[key] = scratch
        }
        scratch.busy = true
        defer {
            scratch.vertices.removeAll(keepingCapacity: scratch.vertices.capacity <= maxRetainedVertices)
            scratch.busy = false
        }
        return try body(&scratch.vertices)
    }

    static func clearScratch() {
        let locals = RuneExecutionContext.locals
        if let cached = locals[key] as? Scratch, !cached.busy {
            locals.removeObject(forKey: key)
        }
    }

    /// Use the shader's lexicographic edge ordering. At a zero side value a hard
    /// edge admits a whole half-plane within its padded quad. All three tests
    /// matter because floating-point subtraction depends on the chosen origin.
    @inline(__always)
    private static func ownsSide(_ a: Point, _ b: Point, _ c: Point) -> Bool {
        let swap = a.x > b.x || (a.x == b.x && a.y > b.y)
        let lo = swap ? b : a
        let hi = swap ? a : b
        let side = (hi.x - lo.x) * (c.y - lo.y) - (hi.y - lo.y) * (c.x - lo.x)
        return side.isFinite && side != 0
    }

    @inline(__always)
    static func visible(_ a: Point, _ b: Point, _ c: Point, mask: UInt32) -> Bool {
        mask != 0 || (ownsSide(a, b, c) && ownsSide(b, c, a) && ownsSide(c, a, b))
    }

    static func triangles(
        _ vertices: [Vec2], _ triangles: [Triangle], antiAlias: Bool = true,
        at: (Vec2) -> Point, fill: (Int) -> SIMD4<Float>, emit: Emit
    ) {
        drawTriangles(vertices, count: triangles.count, antiAlias: antiAlias,
                      read: { StrokeTriangle(triangles[$0]) }, at: at, fill: fill, emit: emit)
    }

    static func triangles(
        _ vertices: [Vec2], _ triangles: [StrokeTriangle],
        at: (Vec2) -> Point, fill: (Int) -> SIMD4<Float>, emit: Emit
    ) {
        drawTriangles(vertices, count: triangles.count, antiAlias: true,
                      read: { triangles[$0] }, at: at, fill: fill, emit: emit)
    }

    private static func drawTriangles(
        _ vertices: [Vec2], count: Int, antiAlias: Bool, read: (Int) -> StrokeTriangle,
        at: (Vec2) -> Point, fill: (Int) -> SIMD4<Float>, emit: Emit
    ) {
        guard count > 0 else { return }
        func draw(_ point: (Int) -> Point) {
            for index in 0..<count {
                let triangle = read(index)
                let a = point(triangle.a), b = point(triangle.b), c = point(triangle.c)
                let mask = antiAlias ? UInt32(triangle.aaMask) : 0
                guard visible(a, b, c, mask: mask) else { continue }
                emit(a, b, c, mask, fill(index))
            }
        }
        // Small, isolated ears are cheaper to transform on demand.
        if 3 * count > vertices.count + 4 {
            withVertices { points in
                points.reserveCapacity(vertices.count)
                for vertex in vertices { points.append(at(vertex)) }
                draw { points[$0] }
            }
        } else {
            draw { at(vertices[$0]) }
        }
    }

    static func push(
        _ vertices: [Vec2], _ triangles: [Triangle], at: (Vec2) -> Point,
        fill: SIMD4<Float>, clip: SIMD4<Float>, fade: SIMD4<UInt32>,
        instances: inout [RenderInstance], marks: inout [UInt32]
    ) {
        self.triangles(vertices, triangles, at: at, fill: { _ in fill }) { a, b, c, mask, color in
            instances.append(ShapeGradientPaint.triangleInstance(
                a, b, c, aa: mask, fill: color, clip: clip, fade: fade))
            marks.append(0)
        }
    }

    static func push(
        _ vertices: [Vec2], _ triangles: [StrokeTriangle], at: (Vec2) -> Point,
        fill: SIMD4<Float>, clip: SIMD4<Float>, fade: SIMD4<UInt32>,
        instances: inout [RenderInstance], marks: inout [UInt32]
    ) {
        self.triangles(vertices, triangles, at: at, fill: { _ in fill }) { a, b, c, mask, color in
            instances.append(ShapeGradientPaint.triangleInstance(
                a, b, c, aa: mask, fill: color, clip: clip, fade: fade))
            marks.append(0)
        }
    }

    private struct Edge: Hashable {
        let lo: SIMD2<Int64>
        let hi: SIMD2<Int64>
        init(_ a: SIMD2<Int64>, _ b: SIMD2<Int64>) {
            let swap = a.x > b.x || (a.x == b.x && a.y > b.y)
            lo = swap ? b : a
            hi = swap ? a : b
        }
    }

    /// Triangle lists use unshared vertices. Join coincident edges to 1/64 pt
    /// and count only visible triangles, so skipped fills leave an AA edge.
    static func ready(_ points: [Vec2], palette: [SIMD4<Float>], at: (Vec2) -> Point, emit: Emit) {
        guard !palette.isEmpty, points.count >= 3, palette.contains(where: { $0.w > 0.0005 }) else { return }
        func quantize(_ v: Float) -> Int64 {
            let scaled = (v * 64).rounded()
            if scaled >= Float(Int64.max) { return .max }
            if scaled <= Float(Int64.min) { return .min }
            return Int64(scaled)
        }
        func quantizePoint(_ p: Vec2) -> SIMD2<Int64> {
            SIMD2(quantize(p.x), quantize(p.y))
        }
        var edges: [Edge: Int] = [:]
        var kept: [(Int, Edge, Edge, Edge)] = []
        edges.reserveCapacity(points.count)
        kept.reserveCapacity(points.count / 3)
        for triangle in 0..<(points.count / 3) {
            let i = triangle * 3
            let a = points[i], b = points[i + 1], c = points[i + 2]
            guard palette[min(triangle, palette.count - 1)].w > 0.0005,
                  a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite,
                  c.x.isFinite, c.y.isFinite else { continue }
            let qa = quantizePoint(a), qb = quantizePoint(b), qc = quantizePoint(c)
            let ab = Edge(qa, qb), bc = Edge(qb, qc), ca = Edge(qc, qa)
            edges[ab, default: 0] += 1
            edges[bc, default: 0] += 1
            edges[ca, default: 0] += 1
            kept.append((i, ab, bc, ca))
        }
        for (i, ab, bc, ca) in kept {
            let mask: UInt32 = (edges[ab] == 1 ? 1 : 0)
                | (edges[bc] == 1 ? 2 : 0) | (edges[ca] == 1 ? 4 : 0)
            let a = at(points[i]), b = at(points[i + 1]), c = at(points[i + 2])
            guard visible(a, b, c, mask: mask) else { continue }
            emit(a, b, c, mask, palette[min(i / 3, palette.count - 1)])
        }
    }

    /// Both terminal overlays and the reference scene use straight-alpha
    /// colours but share the production geometry and edge-ownership tests.
    static func pushReference(
        _ op: Shape.Op, at: (Vec2) -> Point, color: (Color) -> SIMD4<Float>,
        clip: SIMD4<Float>, primitives: inout [Primitive]
    ) {
        func emit(_ a: Point, _ b: Point, _ c: Point, _ mask: UInt32, _ ink: SIMD4<Float>) {
            primitives.append(.triangle(v0: a, v1: b, v2: c, aaMask: UInt8(mask), color: ink, clip: clip))
        }
        let ink: SIMD4<Float>
        let vertices: [Vec2]
        let mesh: [Triangle]
        switch op {
        case let .fill(points, fill):
            ink = color(fill)
            guard ink.w > 0.0005 else { return }
            vertices = points
            mesh = Shape.triangulate(points)
        case let .fillCompound(contours, rule, fill):
            ink = color(fill)
            guard ink.w > 0.0005 else { return }
            (vertices, mesh) = Shape.triangulateCompound(contours, rule: rule)
        case .fillArea, .fillDiagram:
            guard let (points, faces, fill) = op.triangulatedArea() else { return }
            ink = color(fill)
            guard ink.w > 0.0005 else { return }
            vertices = points
            mesh = faces
        case let .tris(points, colors):
            ready(points, palette: colors.map(color), at: at, emit: emit)
            return
        default: return
        }
        triangles(vertices, mesh, at: at, fill: { _ in ink }, emit: emit)
    }
}
