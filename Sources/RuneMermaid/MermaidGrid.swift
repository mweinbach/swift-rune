#if !os(WASI) || !RUNE_BROWSER_ASSETS
import Foundation

/// Uniform 2D CSR spatial grid over axis-aligned boxes `(x0, y0, x1, y1)`, used by
/// `RouteCtx` to bound obstacle clearance queries on large layered diagrams (`layout/grid.rs`).
enum SpatialBox {
    @inline(__always)
    static func overlaps(_ a: (Float, Float, Float, Float), _ b: (Float, Float, Float, Float)) -> Bool {
        a.0 <= b.2 && a.2 >= b.0 && a.1 <= b.3 && a.3 >= b.1
    }
}

struct SpatialGrid: Sendable {
    private let minX: Float
    private let minY: Float
    private let maxX: Float
    private let maxY: Float
    private let invCellX: Float
    private let invCellY: Float
    private let nx: Int
    private let ny: Int
    private let offsets: [Int]
    private let entries: [Int]

    init(boxes: [(Float, Float, Float, Float)]) {
        self.init(items: boxes) { $0 }
    }

    init<T>(items: [T], rect: (T) -> (Float, Float, Float, Float)) {
        if items.isEmpty {
            self.minX = 0; self.minY = 0
            self.maxX = 0; self.maxY = 0
            self.invCellX = 1; self.invCellY = 1
            self.nx = 0; self.ny = 0
            self.offsets = []
            self.entries = []
            return
        }
        var loX = Float.greatestFiniteMagnitude
        var loY = Float.greatestFiniteMagnitude
        var hiX = -Float.greatestFiniteMagnitude
        var hiY = -Float.greatestFiniteMagnitude
        for it in items {
            let b = rect(it)
            if b.0.isFinite && b.1.isFinite && b.2.isFinite && b.3.isFinite {
                loX = min(loX, b.0)
                loY = min(loY, b.1)
                hiX = max(hiX, b.2)
                hiY = max(hiY, b.3)
            }
        }
        if loX > hiX {
            self.minX = 0; self.minY = 0
            self.maxX = 0; self.maxY = 0
            self.invCellX = 1; self.invCellY = 1
            self.nx = 0; self.ny = 0
            self.offsets = []
            self.entries = []
            return
        }
        let w = max(hiX - loX, 1.0)
        let h = max(hiY - loY, 1.0)
        let nx = min(max(Int(ceilf(w / 128.0)), 1), 64)
        let ny = min(max(Int(ceilf(h / 128.0)), 1), 128)
        let invCellX = 1.0 / max(w / Float(nx), 1.0)
        let invCellY = 1.0 / max(h / Float(ny), 1.0)
        let cells = nx * ny

        func cellRange(_ b: (Float, Float, Float, Float)) -> (Int, Int, Int, Int) {
            let cx0 = min(max(Int(floorf((b.0 - loX) * invCellX)), 0), nx - 1)
            let cx1 = min(max(Int(floorf((b.2 - loX) * invCellX)), 0), nx - 1)
            let cy0 = min(max(Int(floorf((b.1 - loY) * invCellY)), 0), ny - 1)
            let cy1 = min(max(Int(floorf((b.3 - loY) * invCellY)), 0), ny - 1)
            return (cx0, cx1, cy0, cy1)
        }

        var counts = Array(repeating: 0, count: cells)
        for it in items {
            let b = rect(it)
            if !(b.0.isFinite && b.1.isFinite && b.2.isFinite && b.3.isFinite) { continue }
            let (cx0, cx1, cy0, cy1) = cellRange(b)
            for cy in cy0...cy1 {
                let row = cy * nx
                for cx in cx0...cx1 {
                    counts[row + cx] += 1
                }
            }
        }

        var offsets = Array(repeating: 0, count: cells + 1)
        for i in 0..<cells {
            offsets[i + 1] = offsets[i] + counts[i]
        }
        var entries = Array(repeating: 0, count: offsets[cells])
        var cursor = Array(offsets[0..<cells])
        for (idx, it) in items.enumerated() {
            let b = rect(it)
            if !(b.0.isFinite && b.1.isFinite && b.2.isFinite && b.3.isFinite) { continue }
            let (cx0, cx1, cy0, cy1) = cellRange(b)
            for cy in cy0...cy1 {
                let row = cy * nx
                for cx in cx0...cx1 {
                    let cell = row + cx
                    entries[cursor[cell]] = idx
                    cursor[cell] += 1
                }
            }
        }

        self.minX = loX; self.minY = loY
        self.maxX = hiX; self.maxY = hiY
        self.invCellX = invCellX; self.invCellY = invCellY
        self.nx = nx; self.ny = ny
        self.offsets = offsets
        self.entries = entries
    }

    func query(_ q: (Float, Float, Float, Float), _ body: (Int) -> Void) {
        if nx == 0 || ny == 0 || q.2 < minX || q.0 > maxX || q.3 < minY || q.1 > maxY {
            return
        }
        let cx0 = min(max(Int(floorf((q.0 - minX) * invCellX)), 0), nx - 1)
        let cx1 = min(max(Int(floorf((q.2 - minX) * invCellX)), 0), nx - 1)
        let cy0 = min(max(Int(floorf((q.1 - minY) * invCellY)), 0), ny - 1)
        let cy1 = min(max(Int(floorf((q.3 - minY) * invCellY)), 0), ny - 1)
        for cy in cy0...cy1 {
            let row = cy * nx
            for cx in cx0...cx1 {
                let cell = row + cx
                let start = offsets[cell]
                let end = offsets[cell + 1]
                var i = start
                while i < end {
                    body(entries[i])
                    i += 1
                }
            }
        }
    }
}
#endif
