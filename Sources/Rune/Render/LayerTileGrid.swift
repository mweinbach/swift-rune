import Foundation

// Layer-coordinate tiles are stable under integer scrolling. A shorter
// final row or column uses its exact content extent inside a 64 px bucket.
public let CACHE_TILE_SIZE: UInt32 = 512
public let MAX_TILED_CACHE_DIM: UInt32 = 1 << 18
public let MAX_TILED_COORD: Float = Float(1 << 19)
public let MAX_VISIBLE_TILES_PER_LAYER = 256
#if os(WASI)
public let MAX_RETAINED_TARGETS = 896
public let MAX_SPARE_TARGETS = 256
#else
public let MAX_RETAINED_TARGETS = 1024
public let MAX_SPARE_TARGETS = 512
#endif

public func canTileCacheBounds(_ edges: SIMD4<Float>) -> Bool {
    guard abs(edges.x) <= MAX_TILED_COORD, abs(edges.y) <= MAX_TILED_COORD,
          abs(edges.z) <= MAX_TILED_COORD, abs(edges.w) <= MAX_TILED_COORD else { return false }
    let w = edges.z - edges.x, h = edges.w - edges.y
    return w > 0 && h > 0 && w <= Float(MAX_TILED_CACHE_DIM) && h <= Float(MAX_TILED_CACHE_DIM)
}

public func packTileCoord(_ col: UInt32, _ row: UInt32) -> UInt64 {
    (UInt64(row) << 32) | UInt64(col)
}

struct TileKey: Sendable, Hashable {
    let node: UInt64
    let signature: UInt64
    let col: UInt32
    let row: UInt32

    var coordinate: UInt64 { packTileCoord(col, row) }
}

struct TilePlacement: Sendable, Equatable {
    let col: UInt32
    let row: UInt32
    let rect: SIMD4<Float>
    let bucket: SIMD2<UInt32>
    var contentSize: SIMD2<UInt32> { SIMD2(UInt32(rect.z), UInt32(rect.w)) }
}

struct TileGrid: Sendable, Equatable {
    let origin: SIMD2<Float>
    let layerSize: SIMD2<UInt32>
    let tileSize: UInt32
    let cols: UInt32
    let rows: UInt32
    let colStart: UInt32
    let colEnd: UInt32
    let rowStart: UInt32
    let rowEnd: UInt32

    static func effectiveTileSize(maxDimension: UInt32) -> UInt32? {
        let unit = LayerPlannerConstants.bucket
        guard maxDimension >= unit else { return nil }
        return min(CACHE_TILE_SIZE, (maxDimension / unit) * unit)
    }

    static func compute(edges: SIMD4<Float>, visible: SIMD4<Float>, tileSize: UInt32) -> TileGrid? {
        let unit = LayerPlannerConstants.bucket
        guard tileSize >= unit, tileSize.isMultiple(of: unit),
              visible.x.isFinite, visible.y.isFinite, visible.z.isFinite, visible.w.isFinite else { return nil }
        let e = SIMD4(floorf(edges.x), floorf(edges.y), ceilf(edges.z), ceilf(edges.w))
        guard canTileCacheBounds(e) else { return nil }
        let w = UInt32(e.z - e.x), h = UInt32(e.w - e.y)
        func ceilDiv(_ value: UInt32) -> UInt32 { value == 0 ? 0 : (value - 1) / tileSize + 1 }
        let cols = ceilDiv(w), rows = ceilDiv(h)
        let x0 = max(visible.x, e.x), y0 = max(visible.y, e.y)
        let x1 = min(visible.z, e.z), y1 = min(visible.w, e.w)
        let shown = x1 > x0 && y1 > y0
        return TileGrid(
            origin: SIMD2(e.x, e.y), layerSize: SIMD2(w, h), tileSize: tileSize,
            cols: cols, rows: rows,
            colStart: shown ? UInt32(floorf(x0 - e.x)) / tileSize : 0,
            colEnd: shown ? min(cols, ceilDiv(UInt32(ceilf(x1 - e.x)))) : 0,
            rowStart: shown ? UInt32(floorf(y0 - e.y)) / tileSize : 0,
            rowEnd: shown ? min(rows, ceilDiv(UInt32(ceilf(y1 - e.y)))) : 0)
    }

    var visibleCount: Int { Int(colEnd - colStart) * Int(rowEnd - rowStart) }

    func placement(col: UInt32, row: UInt32) -> TilePlacement {
        let x = UInt32(clamping: UInt64(col) * UInt64(tileSize))
        let y = UInt32(clamping: UInt64(row) * UInt64(tileSize))
        let w = x < layerSize.x ? min(tileSize, layerSize.x - x) : 0
        let h = y < layerSize.y ? min(tileSize, layerSize.y - y) : 0
        let unit = LayerPlannerConstants.bucket
        return TilePlacement(col: col, row: row,
            rect: SIMD4(origin.x + Float(x), origin.y + Float(y), Float(w), Float(h)),
            bucket: SIMD2((w + unit - 1) / unit * unit, (h + unit - 1) / unit * unit))
    }

    func visibleTiles() -> some Sequence<TilePlacement> {
        (rowStart..<rowEnd).lazy.flatMap { row in
            (colStart..<colEnd).lazy.map { col in placement(col: col, row: row) }
        }
    }
}

struct ResidentTileEntry: Sendable, Equatable {
    let signature: UInt64
    let tileSize: UInt32
    let layerSize: SIMD2<UInt32>
    var coordinates: [UInt64]

    func covers(signature: UInt64, edges: SIMD4<Float>, visible: SIMD4<Float>) -> Bool {
        guard self.signature == signature,
              let grid = TileGrid.compute(edges: edges, visible: visible, tileSize: tileSize),
              grid.layerSize == layerSize, grid.visibleCount > 0,
              grid.visibleCount <= MAX_VISIBLE_TILES_PER_LAYER else { return false }
        let span = Int(grid.colEnd - grid.colStart)
        var low = 0
        for row in grid.rowStart..<grid.rowEnd {
            let first = packTileCoord(grid.colStart, row)
            var high = coordinates.count
            while low < high {
                let mid = low + (high - low) / 2
                if coordinates[mid] < first { low = mid + 1 } else { high = mid }
            }
            guard coordinates.count - low >= span else { return false }
            for offset in 0..<span where coordinates[low + offset] != first + UInt64(offset) { return false }
            low += span
        }
        return true
    }
}

struct RetainedTileInfo: Sendable, Equatable {
    let key: TileKey
    let tileSize: UInt32
    let layerSize: SIMD2<UInt32>
    let contentSize: SIMD2<UInt32>
    let bytes: UInt64

    func matches(_ grid: TileGrid, placement: TilePlacement) -> Bool {
        tileSize == grid.tileSize && layerSize == grid.layerSize && contentSize == placement.contentSize
    }
}

enum TileAdmission: Sendable, Equatable {
    case admit(bytes: UInt64, targetCount: Int, hits: Int, misses: Int, complete: Bool)
    case fallback

    /// A frame with all geometry can fall back to an uncached draw. An
    /// already-elided frame must still use its available visible tiles if
    /// the cache budget shrank between painting and presentation.
    static func evaluate(node: UInt64, signature: UInt64, grid: TileGrid, hasContents: Bool,
                         bpp: UInt64, retained: [TileKey: RetainedTileInfo],
                         remainingBytes: UInt64, remainingTargets: Int) -> Self {
        guard grid.visibleCount > 0, grid.visibleCount <= MAX_VISIBLE_TILES_PER_LAYER, bpp > 0 else {
            return .fallback
        }
        var bytes: UInt64 = 0
        var hits = 0, misses = 0
        for tile in grid.visibleTiles() {
            let key = TileKey(node: node, signature: signature, col: tile.col, row: tile.row)
            let size: UInt64
            if let resident = retained[key], resident.matches(grid, placement: tile) {
                hits += 1
                size = resident.bytes
            } else if hasContents {
                let pixels = UInt64(tile.bucket.x) * UInt64(tile.bucket.y)
                let product = pixels.multipliedReportingOverflow(by: bpp)
                if product.overflow { return .fallback }
                misses += 1
                size = product.partialValue
            } else {
                continue
            }
            guard size <= UInt64.max - bytes else { return .fallback }
            bytes += size
        }
        let count = hits + misses
        let over = bytes > remainingBytes || count > remainingTargets
        if count == 0 || (hasContents && over) { return .fallback }
        return .admit(bytes: bytes, targetCount: count, hits: hits, misses: misses,
                      complete: count == grid.visibleCount && !over)
    }
}
