import Foundation

/// A lazy index into one ordered hit list. Small targets occupy cells, wide
/// targets occupy row bands, and tall targets occupy column bands. A target
/// that spans too many of either is tested on every query. These categories
/// are disjoint, so merging the four lists needs no per-query duplicate set.
final class SpatialHitGrid {
    static let threshold = 64
    private static let maximumCount = min(Int.max / 16, Int(UInt32.max / 16))
    private var viewport = Vec2.zero
    private var count = 0
    private var cols = 0
    private var rows = 0
    private var offsets: [Int] = []
    private var indices: [UInt32] = []
    private var placements: [Placement] = []
    private(set) var rebuilds = 0

    var retainedBytes: Int {
        offsets.capacity * MemoryLayout<Int>.stride +
        indices.capacity * MemoryLayout<UInt32>.stride +
        placements.capacity * MemoryLayout<Placement>.stride
    }

    func invalidate() { count = 0 }

    private enum Placement: Equatable {
        case skip, overflow
        case cells(UInt8, UInt8, UInt8, UInt8)
        case row(UInt8, UInt8)
        case column(UInt8, UInt8)

        @inline(__always)
        func forEachBucket(cols: Int, rows: Int, _ visit: (Int) -> Void) {
            let extra = rows * cols
            switch self {
            case .skip: return
            case .overflow: visit(extra + rows + cols)
            case .row(let a, let b):
                for y in Int(a)...Int(b) { visit(extra + y) }
            case .column(let a, let b):
                for x in Int(a)...Int(b) { visit(extra + rows + x) }
            case .cells(let x0, let y0, let x1, let y1):
                for y in Int(y0)...Int(y1) {
                    let base = y * cols
                    for x in Int(x0)...Int(x1) { visit(base + x) }
                }
            }
        }
    }

    /// Use Double here so even adjacent Float edges assign monotonically to
    /// cells in a very large or very small viewport.
    @inline(__always)
    private func cell(_ value: Float, _ extent: Float, _ dimension: Int) -> Int {
        min(dimension - 1, Int(Double(value) * Double(dimension) / Double(extent)))
    }

    private func place(_ bounds: MotionRect?) -> Placement {
        // Missing paint geometry falls back to the mounted node on dispatch.
        guard let r = bounds else { return .overflow }
        guard r.left < r.right, r.top < r.bottom else { return .skip }
        guard r.left.isFinite, r.right.isFinite, r.top.isFinite, r.bottom.isFinite else { return .overflow }
        guard r.right > 0, r.bottom > 0, r.left < viewport.x, r.top < viewport.y else { return .skip }
        let x0 = cell(max(0, r.left), viewport.x, cols)
        let y0 = cell(max(0, r.top), viewport.y, rows)
        let x1 = cell(min(viewport.x, r.right).nextDown, viewport.x, cols)
        let y1 = cell(min(viewport.y, r.bottom).nextDown, viewport.y, rows)
        let dx = x1 - x0 + 1, dy = y1 - y0 + 1
        if dx * dy <= 16 { return .cells(UInt8(x0), UInt8(y0), UInt8(x1), UInt8(y1)) }
        if dy <= 4 { return .row(UInt8(y0), UInt8(y1)) }
        if dx <= 4 { return .column(UInt8(x0), UInt8(x1)) }
        return .overflow
    }

    private func rebuild(_ count: Int, _ viewport: Vec2, _ bounds: (Int) -> MotionRect?) {
        self.count = count
        self.viewport = viewport
        rebuilds &+= 1
        let target = Double(min(4096, max(64, count / 2)))
        let aspect = min(8, max(0.125, Double(viewport.x) / Double(viewport.y)))
        cols = min(64, max(8, Int((target * aspect).squareRoot().rounded())))
        rows = min(64, max(8, Int((target / Double(cols)).rounded())))
        let buckets = cols * rows + rows + cols + 1
        offsets.removeAll(keepingCapacity: true)
        offsets.append(contentsOf: repeatElement(0, count: buckets + 1))
        placements.removeAll(keepingCapacity: true)
        placements.reserveCapacity(count)
        for i in 0..<count {
            let p = place(bounds(i))
            placements.append(p)
            p.forEachBucket(cols: cols, rows: rows) { offsets[$0] += 1 }
        }
        for i in 1...buckets { offsets[i] += offsets[i - 1] }
        indices.removeAll(keepingCapacity: true)
        indices.append(contentsOf: repeatElement(0, count: offsets[buckets]))
        // The prefix sums double as write cursors. Filling backwards leaves
        // each bucket sorted in paint order and restores its starting offset.
        for i in placements.indices.reversed() {
            placements[i].forEachBucket(cols: cols, rows: rows) { bucket in
                offsets[bucket] -= 1
                indices[offsets[bucket]] = UInt32(i)
            }
        }
    }

    /// An ordered grid stores broad-phase cells only. Carry the same
    /// buckets when each current entry still occupies its previous cells.
    /// Every candidate still tests the freshly painted shape and clip.
    func matches(count: Int, viewport: Vec2, bounds: (Int) -> MotionRect?) -> Bool {
        guard self.count == count, self.viewport == viewport, placements.count == count else { return false }
        for i in placements.indices where place(bounds(i)) != placements[i] { return false }
        return true
    }

    static func canIndex(count: Int, viewport: Vec2, point: Vec2) -> Bool {
        count >= threshold && count <= maximumCount &&
        viewport.x.isFinite && viewport.y.isFinite &&
        point.x >= 0 && point.y >= 0 && point.x < viewport.x && point.y < viewport.y
    }

    /// A zoom round trip on Windows can land an ulp to either side of a cell.
    func cellSafeForULP(_ point: Vec2) -> Bool {
        if count == 0 { return true }
        guard point.x.nextDown >= 0, point.y.nextDown >= 0,
              point.x.nextUp < viewport.x, point.y.nextUp < viewport.y else { return false }
        return cell(point.x.nextDown, viewport.x, cols) == cell(point.x.nextUp, viewport.x, cols)
            && cell(point.y.nextDown, viewport.y, rows) == cell(point.y.nextUp, viewport.y, rows)
    }

    func query(count: Int, viewport: Vec2, point: Vec2, descending: Bool = false,
               bounds: (Int) -> MotionRect?) -> Cursor? {
        guard Self.canIndex(count: count, viewport: viewport, point: point) else { return nil }
        if self.count != count || self.viewport != viewport { rebuild(count, viewport, bounds) }
        let x = cell(point.x, viewport.x, cols)
        let y = cell(point.y, viewport.y, rows)
        let extra = cols * rows
        let buckets = SIMD4(y * cols + x, extra + y, extra + rows + x, extra + rows + cols)
        var low = SIMD4<Int>.zero, high = low
        for i in 0..<4 {
            low[i] = offsets[buckets[i]]
            high[i] = offsets[buckets[i] + 1]
        }
        return Cursor(values: indices, low: low, high: high, descending: descending)
    }

    struct Cursor: Sequence, IteratorProtocol {
        fileprivate let values: [UInt32]
        fileprivate var low: SIMD4<Int>
        fileprivate var high: SIMD4<Int>
        fileprivate let descending: Bool

        @inline(__always)
        mutating func next() -> Int? {
            var source = -1
            var best = descending ? Int.min : Int.max
            for i in 0..<4 where low[i] < high[i] {
                let value = Int(values[descending ? high[i] - 1 : low[i]])
                if descending ? value > best : value < best {
                    best = value
                    source = i
                }
            }
            guard source >= 0 else { return nil }
            if descending { high[source] -= 1 } else { low[source] += 1 }
            return best
        }
    }
}

extension HitGeometry {
    /// Use the same clipped text outsets as unturnedLocalPoint. A projected
    /// box is only a conservative filter. Exact inverse and slant tests follow.
    func indexedBounds(_ region: MotionRect? = nil) -> MotionRect {
        guard !isExiting else { return .zero }
        var shown = intersectRects(clipRect, rect.expandedHorizontally(textOutset))
        if let region { shown = intersectRects(shown, region) }
        guard shown.left < shown.right, shown.top < shown.bottom else { return .zero }
        guard let turn else { return intersectRects(shown, outerClip) }
        guard !turn.isSingular else { return .zero }
        let b = turn.bbox(shown)
        guard b.left.isFinite, b.right.isFinite, b.top.isFinite, b.bottom.isFinite else { return outerClip }
        let pad = max(1, max(abs(b.left), abs(b.top), abs(b.right), abs(b.bottom)) * 0.0001)
        return intersectRects(.init(left: b.left - pad, top: b.top - pad,
                                    right: b.right + pad, bottom: b.bottom + pad), outerClip)
    }
}
