import Foundation
#if os(Android)
import Android
#endif

/// Progressive Gaussian blur at one scroll edge, expressed in device pixels.
public struct ScrollFadeBlurEdge: Sendable, Equatable {
    public static let minimumSigma: Float = 1e-3
    public var stripWidthPx: Float
    public var sigmaEdgePx: Float

    public init(stripWidthPx: Float = 0, sigmaEdgePx: Float = 0) {
        self.stripWidthPx = stripWidthPx
        self.sigmaEdgePx = sigmaEdgePx
    }

    public var isActive: Bool {
        stripWidthPx.isFinite && stripWidthPx > 0 && sigmaEdgePx.isFinite && sigmaEdgePx > Self.minimumSigma
    }
}

public struct ScrollFadeExemptRange: Sendable, Equatable {
    public var start: UInt32
    public var end: UInt32
    public var edgeMask: UInt8

    public init(start: UInt32, end: UInt32, edgeMask: UInt8) {
        self.start = start
        self.end = end
        self.edgeMask = edgeMask
    }
}

public struct LayerScrollFadeBlurDraw: Sendable, Equatable {
    public var layerInstance: UInt32
    /// Left, top, right, bottom viewport bounds in device pixels.
    public private(set) var clipRect: SIMD4<Float>
    public let edges: [ScrollFadeBlurEdge]
    public var exemptRanges: [ScrollFadeExemptRange] = []

    public init?(layerInstance: UInt32, clipRect: SIMD4<Float>, edges: [ScrollFadeBlurEdge]) {
        let clip = cleanFilterVector(clipRect)
        guard clip.z > clip.x, clip.w > clip.y, edges.count == 4 else { return nil }
        let active = edges.map { edge -> ScrollFadeBlurEdge in
            guard edge.isActive else { return .init() }
            return .init(stripWidthPx: edge.stripWidthPx, sigmaEdgePx: min(64, edge.sigmaEdgePx))
        }
        guard active.contains(where: { $0.isActive }) else { return nil }
        self.layerInstance = layerInstance
        self.clipRect = clip
        self.edges = active
    }

    public var stateHash: UInt64 {
        var h = FilterHash()
        h.vector(clipRect)
        for edge in edges {
            h.scalar(edge.stripWidthPx)
            h.scalar(edge.sigmaEdgePx)
        }
        h.word(UInt64(exemptRanges.count))
        for r in exemptRanges {
            h.word(UInt64(r.start))
            h.word(UInt64(r.end))
            h.word(UInt64(r.edgeMask))
        }
        return h.value
    }

    public mutating func translate(dx: Float, dy: Float) {
        clipRect += cleanFilterVector(SIMD4(dx, dy, dx, dy))
    }

    public mutating func shiftInstances(from at: UInt32, by delta: UInt32) {
        func shift(_ i: UInt32) -> UInt32 { i < at ? i : i + min(delta, .max - i) }
        layerInstance = shift(layerInstance)
        for i in exemptRanges.indices {
            exemptRanges[i].start = shift(exemptRanges[i].start)
            exemptRanges[i].end = shift(exemptRanges[i].end)
        }
    }

    public func evalSigma(edge: Int, at pos: SIMD2<Float>) -> Float {
        guard edges.indices.contains(edge), edges[edge].isActive else { return 0 }
        let dist = (pos[edge & 1] - clipRect[edge]) * (edge < 2 ? 1 : -1)
        let t = min(1, max(0, 1 - dist / edges[edge].stripWidthPx))
        return edges[edge].sigmaEdgePx * t * t
    }

    public struct StripGeometry: Sendable, Equatable {
        public var edge: Int
        public var visRect, tmpRect, capRect: SIMD4<Float>
        public var stripWidthPx, sigmaEdgePx: Float
        public var edgeDir: SIMD4<Float>

        public func uniforms(clipRect: SIMD4<Float>, crossAxis: Bool) -> [SIMD4<Float>] {
            let r = crossAxis ? tmpRect : capRect
            let x0 = max(clipRect.x, r.x) - r.x + 0.5
            let y0 = max(clipRect.y, r.y) - r.y + 0.5
            let x1 = max(x0, min(clipRect.z, r.z) - r.x - 0.5)
            let y1 = max(y0, min(clipRect.w, r.w) - r.y - 0.5)
            let axis = crossAxis ? SIMD4(0, 0, abs(edgeDir.w), abs(edgeDir.z))
                : SIMD4(tmpRect.x, tmpRect.y, abs(edgeDir.z), abs(edgeDir.w))
            return [edgeDir, SIMD4(stripWidthPx, sigmaEdgePx, r.x, r.y), SIMD4(x0, y0, x1, y1), axis]
        }
    }

    public struct StripLayout: Sendable, Equatable {
        public var strips = [StripGeometry?](repeating: nil, count: 4)
        public var interior: SIMD4<Float>?
        public var viewportBounds: SIMD4<Float>
        public var activeCount: Int { strips.compactMap { $0 }.count }
    }

    /// Partition the viewport into disjoint strips and a sharp middle. Top and
    /// bottom own the corners. The capture rectangles include Gaussian padding.
    public var stripLayout: StripLayout {
        let c = clipRect
        let v = SIMD4(floor(c.x), floor(c.y), ceil(c.z), ceil(c.w))
        var result = StripLayout(viewportBounds: v)
        var mid = v
        for i in [1, 0] {
            if i == 0, mid.w <= mid.y { break }
            if edges[i].isActive {
                let center = min(v[i + 2], max(v[i], ((c[i] + c[i + 2]) * 0.5).rounded()))
                let limit = edges[i + 2].isActive ? center : v[i + 2]
                mid[i] = max(v[i], min(limit, ceil(c[i] + edges[i].stripWidthPx)))
            }
            if edges[i + 2].isActive {
                let inner = floor(c[i + 2] - edges[i + 2].stripWidthPx)
                mid[i + 2] = min(v[i + 2], max(mid[i], inner))
            }
        }
        if mid.z > mid.x, mid.w > mid.y { result.interior = mid }
        for i in 0..<4 where edges[i].isActive && mid[i] != v[i] {
            let opposite = i ^ 2
            let e = edges[i]
            let radius = ceil(3 * e.sigmaEdgePx)
            let reach = max(e.stripWidthPx, radius) + 2
            var vis = v
            vis[opposite] = mid[i]
            if i & 1 == 0 {
                vis.y = mid.y
                vis.w = mid.w
            }
            var tmp = vis
            if i & 1 == 0, mid.y > v.y || mid.w < v.w {
                tmp.y = max(v.y, mid.y - radius)
                tmp.w = min(v.w, mid.w + radius)
            }
            var cap = tmp
            if i < 2 { cap[opposite] = max(mid[i], min(v[opposite], ceil(c[i] + reach))) }
            else { cap[opposite] = min(mid[i], max(v[opposite], floor(c[i] - reach))) }
            var dir = i < 2 ? SIMD4(c.x, c.y, 0, 0) : SIMD4(c.z, c.w, 0, 0)
            dir[(i & 1) + 2] = i < 2 ? 1 : -1
            result.strips[i] = StripGeometry(edge: i, visRect: vis, tmpRect: tmp, capRect: cap,
                                             stripWidthPx: e.stripWidthPx, sigmaEdgePx: e.sigmaEdgePx,
                                             edgeDir: dir)
        }
        return result
    }

    public func toUniforms() -> [SIMD4<Float>] {
        var widths = SIMD4<Float>.zero
        var sigmas = SIMD4<Float>.zero
        var inner = stripLayout.viewportBounds
        for (i, strip) in stripLayout.strips.enumerated() {
            guard let strip else { continue }
            widths[i] = strip.stripWidthPx
            sigmas[i] = strip.sigmaEdgePx
            inner[i] = strip.visRect[i ^ 2]
        }
        return [clipRect, widths, sigmas, inner]
    }
}
