import Foundation
import RuneMotion

/// Statistics of a complete outline record, after monotone splitting.
public struct DiagramBuildStats: Sendable, Equatable {
    public let bandCount: Int
    public let totalCurves: Int
    public let maxCurvesInBand: Int
    public let texelCount: Int

    internal func rejection(
        bbox: SIMD4<Float>, scale: Float, budget: PathBudget
    ) -> PathFallbackReason? {
        if totalCurves > budget.maxTotalCurves { return .totalCurveBudgetExceeded }
        if maxCurvesInBand > budget.maxCurvesPerBand { return .bandCurveBudgetExceeded }
        if texelCount > budget.effectiveMaxRecordTexels { return .recordOffsetOverflow }
        let bounds = MotionRect(left: bbox.x, top: bbox.y, right: bbox.z, bottom: bbox.w)
        let area = DiagramPathSpec.projectedQuadAreaPx(bounds, scale: scale)
        if !area.isFinite || !budget.maxProjectedAreaPx.isFinite || area > budget.maxProjectedAreaPx {
            return .projectedAreaBudgetExceeded
        }
        return nil
    }
}

public struct CompiledDiagramPath: Sendable, Equatable {
    public let texels: [SIMD4<UInt32>]
    /// The glyph outline shader uses Y-up bounds.
    public let bbox: SIMD4<Float>
    public let stats: DiagramBuildStats
    public var heapBytes: Int { texels.capacity * MemoryLayout<SIMD4<UInt32>>.stride }
}

public struct ResolvedAnalyticPath: Sendable, Equatable {
    public let record: UInt32
    public let bbox: SIMD4<Float>
    public let scale: Float
    public let stats: DiagramBuildStats

    public func outlineAndRect(origin: Vec2) -> (outline: GlyphOutline, rect: SIMD4<Float>) {
        let outline = GlyphOutline(pen: SIMD2(origin.x, origin.y), scale: scale, zoom: 1, record: record)
        return (outline, outline.rect(bbox: bbox))
    }
}

public enum DiagramPathResolution: Sendable, Equatable {
    case analytic(ResolvedAnalyticPath)
    case fallback(PathFallbackReason)

    public var choice: PathBackendChoice {
        switch self {
        case .analytic: return .analyticFill
        case .fallback(let reason): return .fallbackTriangulated(reason)
        }
    }
}

/// Compile without reserving atlas space. The packed record is independent of
/// placement, color and scale. The projected-area check still uses the scale.
public func compileDiagramPath(
    _ spec: DiagramPathSpec, transform: DiagramPathTransform, budget: PathBudget = .default
) -> Result<CompiledDiagramPath, PathFallbackReason> {
    spec.classifyPreflight(transform: transform, budget: budget).flatMap { scale in
        OutlineBuilder.compileDiagramPath(spec, scale: scale, budget: budget)
    }
}

extension OutlineBuilder {
    static func compileDiagramPath(
        _ spec: DiagramPathSpec, scale: Float, budget: PathBudget
    ) -> Result<CompiledDiagramPath, PathFallbackReason> {
        do {
            return .success(try buildDiagramPath(spec, scale: scale, budget: budget))
        } catch {
            return .failure(error)
        }
    }

    private static func buildDiagramPath(
        _ spec: DiagramPathSpec, scale: Float, budget: PathBudget
    ) throws(PathFallbackReason) -> CompiledDiagramPath {
        let limit = max(4, min(1024, budget.maxTotalCurves)) * 4
        var contours = try closedContours(spec, rawLimit: limit)
        let area = signedArea(contours)
        guard area.isFinite else { throw .nonFiniteGeometry }
        if area < 0 { contours = reverse(contours) }

        // Radius is zero for diagram fills. Neutral direction codes avoid
        // glyph dilation connectors and their extra per-band references.
        let neutral = code(x: 0, y: 0) | (code(x: 0, y: 0) << 4)
        var elements: [Element] = []
        var pieces: [Quad] = []
        var x0 = Double.infinity, x1 = -Double.infinity
        var y0 = Double.infinity, y1 = -Double.infinity
        for contour in contours {
            for q in contour {
                if q.x0 == q.cx, q.x0 == q.x1, q.y0 == q.cy, q.y0 == q.y1 { continue }
                pieces.removeAll(keepingCapacity: true)
                monotone(q, into: &pieces)
                for s in pieces where s.y0 != s.cy || s.y0 != s.y1 {
                    guard elements.count < budget.maxTotalCurves else { throw .totalCurveBudgetExceeded }
                    elements.append(Element(q: s, code: neutral))
                    x0 = min(x0, s.x0, s.cx, s.x1)
                    x1 = max(x1, s.x0, s.cx, s.x1)
                    y0 = min(y0, s.y0, s.cy, s.y1)
                    y1 = max(y1, s.y0, s.cy, s.y1)
                }
            }
        }
        guard !elements.isEmpty else { throw .emptyPath }
        let box = SIMD4(Float(x0), Float(y0), Float(x1), Float(y1))
        guard box.x.isFinite, box.y.isFinite, box.z.isFinite, box.w.isFinite else { throw .nonFiniteGeometry }
        guard box.z > box.x, box.w > box.y else { throw .emptyPath }
        let bounds = MotionRect(left: box.x, top: box.y, right: box.z, bottom: box.w)
        let projected = DiagramPathSpec.projectedQuadAreaPx(bounds, scale: scale)
        guard projected.isFinite, projected <= budget.maxProjectedAreaPx else {
            throw .projectedAreaBudgetExceeded
        }

        // Verify all curve and relative-offset bounds before encoding. The
        // shader cannot recover from a truncated list or a wrapped index.
        guard budget.maxCurvesPerBand > 0 else { throw .bandCurveBudgetExceeded }
        var count = min(maxBands, (elements.count + targetPerBand - 1) / targetPerBand)
        var inverse = count > 1 ? Double(count) / (y1 - y0) : 0
        if inverse == 0 || !Float(inverse).isFinite {
            count = 1
            inverse = 0
        }
        func band(_ y: Double) -> Int {
            min(count - 1, max(0, Int(floor((y - y0) * inverse))))
        }
        var buckets = [[Int]](repeating: [], count: count)
        var maxInBand = 0, texels = 1 + count
        for (index, element) in elements.enumerated() {
            let (lo, hi) = element.yRange
            for i in band(lo)...band(hi) {
                guard buckets[i].count < budget.maxCurvesPerBand else { throw .bandCurveBudgetExceeded }
                buckets[i].append(index)
                maxInBand = max(maxInBand, buckets[i].count)
                texels += 2
            }
        }
        guard texels <= budget.effectiveMaxRecordTexels else { throw .recordOffsetOverflow }
        if selfIntersects(contours) { throw .selfIntersecting }
        guard abs(area) > 1e-9 else { throw .emptyPath }
        let stats = DiagramBuildStats(bandCount: count, totalCurves: elements.count,
                                      maxCurvesInBand: maxInBand, texelCount: texels)
        if let reason = stats.rejection(bbox: box, scale: scale, budget: budget) { throw reason }
        let encoded = encodeBuckets(&buckets, elements: elements, y0: y0, invH: inverse, capacity: texels)
        assert(encoded.count == texels)
        return CompiledDiagramPath(texels: encoded, bbox: box, stats: stats)
    }

    /// Preflight already verified grammar and finiteness. Count even zero
    /// length commands against the raw limit before discarding them.
    private static func closedContours(
        _ spec: DiagramPathSpec, rawLimit: Int
    ) throws(PathFallbackReason) -> [[Quad]] {
        func point(_ p: Vec2) -> SIMD2<Double> { SIMD2(Double(p.x), -Double(p.y)) }
        var raw = 0
        func consume(_ count: Int = 1) throws(PathFallbackReason) {
            guard count <= rawLimit - raw else { throw .totalCurveBudgetExceeded }
            raw += count
        }
        var result: [[Quad]] = []
        var current: [Quad] = []
        var a = SIMD2<Double>.zero, start = a
        var open = false
        func line(to b: SIMD2<Double>) throws(PathFallbackReason) {
            try consume()
            guard a != b else { return }
            current.append(Quad(x0: a.x, y0: a.y, cx: (a.x + b.x) * 0.5, cy: (a.y + b.y) * 0.5,
                                x1: b.x, y1: b.y))
            a = b
        }
        for command in spec.commands {
            switch command {
            case .moveTo(let p):
                if open { try consume() }
                open = true
                a = point(p)
                start = a
            case .lineTo(let p):
                try line(to: point(p))
            case .quadTo(let control, let p):
                try consume()
                let b = point(p), c = point(control)
                if b != a || c != a {
                    current.append(Quad(x0: a.x, y0: a.y, cx: c.x, cy: c.y, x1: b.x, y1: b.y))
                }
                a = b
            case .cubicTo(let c1, let c2, let p):
                let b = point(p), u = point(c1), v = point(c2)
                if b == a, u == a, v == a {
                    try consume()
                } else {
                    let pts = [a, u, v, b]
                    let needed = ceil(cbrt(cubicQuadError(pts) / Double(spec.tolerance)))
                    guard needed.isFinite else { throw .nonFiniteGeometry }
                    guard needed <= Double(rawLimit) else { throw .totalCurveBudgetExceeded }
                    let parts = max(1, Int(needed))
                    try consume(parts)
                    cubicQuads(pts, parts: parts, into: &current)
                }
                a = b
            case .close:
                if open, a != start { try line(to: start) }
                if !current.isEmpty {
                    result.append(current)
                    current = []
                }
                open = false
            }
        }
        guard !result.isEmpty else { throw .emptyPath }
        return result
    }
}

extension OutlineBuilder {
    private struct Chord {
        typealias Point = SIMD2<Double>
        let a, b: Point
        let contour, index: Int
        let left, top, right, bottom: Double
        static let epsilon = 1e-7

        init(_ a: Point, _ b: Point, contour: Int, index: Int) {
            self.a = a
            self.b = b
            self.contour = contour
            self.index = index
            left = min(a.x, b.x)
            top = min(a.y, b.y)
            right = max(a.x, b.x)
            bottom = max(a.y, b.y)
        }

        func retraces(_ next: Chord) -> Bool {
            let u = b - a, v = next.b - b
            let lengths = hypot(u.x, u.y) * hypot(v.x, v.y)
            guard lengths > 1e-18 else { return false }
            let det = abs(u.x * v.y - u.y * v.x)
            let dot = u.x * v.x + u.y * v.y
            return det <= Self.epsilon * lengths && dot < -Self.epsilon * lengths
        }

        func cross(_ p: Point) -> Double {
            (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x)
        }

        func contains(_ p: Point) -> Bool {
            let eps = Self.epsilon
            guard p.x >= left - eps, p.x <= right + eps, p.y >= top - eps, p.y <= bottom + eps else {
                return false
            }
            let length = hypot(b.x - a.x, b.y - a.y)
            if length <= eps { return hypot(p.x - a.x, p.y - a.y) <= eps }
            return abs(cross(p)) <= eps * length
        }

        func straddles(_ other: Chord) -> Bool {
            let x = cross(other.a), y = cross(other.b)
            let threshold = Self.epsilon * hypot(b.x - a.x, b.y - a.y)
            return (x > threshold && y < -threshold) || (x < -threshold && y > threshold)
        }

        func intersects(_ other: Chord) -> Bool {
            (straddles(other) && other.straddles(self))
                || contains(other.a) || contains(other.b) || other.contains(a) || other.contains(b)
        }
    }

    /// Sort short chords by left edge to limit comparisons. Neighboring
    /// chords in a closed contour share an endpoint and may form a cusp.
    private static func selfIntersects(_ contours: [[Quad]]) -> Bool {
        var segments: [Chord] = []
        var lengths: [Int] = []
        for (index, contour) in contours.enumerated() {
            let first = segments.count
            func add(_ a: Chord.Point, _ b: Chord.Point) {
                if hypot(b.x - a.x, b.y - a.y) <= 1e-9 { return }
                segments.append(Chord(a, b, contour: index, index: segments.count - first))
            }
            for q in contour {
                let a = Chord.Point(q.x0, q.y0)
                let b = Chord.Point(q.x1, q.y1)
                let c = Chord.Point(q.cx, q.cy)
                let delta = c - (a + b) * 0.5
                if hypot(delta.x, delta.y) <= 1e-9 {
                    add(a, b)
                } else {
                    var previous = a
                    for i in 1...4 {
                        let t = Double(i) / 4, u = 1 - t
                        let p = a * (u * u) + c * (2 * u * t) + b * (t * t)
                        add(previous, p)
                        previous = p
                    }
                }
            }
            lengths.append(segments.count - first)
        }
        segments.sort { $0.left < $1.left }
        for i in segments.indices {
            let a = segments[i], count = lengths[a.contour]
            for b in segments[(i + 1)...] {
                if b.left > a.right + Chord.epsilon { break }
                if b.top > a.bottom + Chord.epsilon || a.top > b.bottom + Chord.epsilon { continue }
                if count > 1, a.contour == b.contour {
                    if (a.index + 1) % count == b.index {
                        if a.retraces(b) { return true }
                        continue
                    }
                    if (b.index + 1) % count == a.index {
                        if b.retraces(a) { return true }
                        continue
                    }
                }
                if a.intersects(b) { return true }
            }
        }
        return false
    }
}
