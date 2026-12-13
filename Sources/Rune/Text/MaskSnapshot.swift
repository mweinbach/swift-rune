// The frame producer copies only a mask descriptor when Windfoil owns the
// raster work. A save may outlive both the window and the outline generation.
struct DeferredGlyphMask: Sendable {
    enum Backing: Sendable {
        case paths(OutlineSources)
        case texels(RenderOutlineAtlas)
    }

    let job: QueuedOutlineFill
    let crop: SIMD2<Int>
    let size: SIMD2<Int>
    let backing: Backing

    init?(job: QueuedOutlineFill, origin: SIMD2<Int>, size: SIMD2<Int>, backing: Backing) {
        guard let w = Int(exactly: job.rect.z), let h = Int(exactly: job.rect.w),
              let startX = Int(exactly: job.rect.x), let startY = Int(exactly: job.rect.y),
              w <= GlyphAtlas.atlasSize, h <= GlyphAtlas.atlasSize,
              origin.x >= startX, origin.y >= startY, size.x > 0, size.y > 0,
              origin.x - startX <= w - size.x, origin.y - startY <= h - size.y else { return nil }
        self.job = job
        self.crop = SIMD2(origin.x - startX, origin.y - startY)
        self.size = size
        self.backing = backing
    }

    /// Reuse the one raw cpu snapshot when a caller supplied packed outline
    /// records. Promoted masks never pin that store or force it to be cloned.
    struct Scratch {
        fileprivate var raw: OutlineStore?
        fileprivate var temporary: OutlineStore?
    }

    func recover(_ scratch: inout Scratch) -> GlyphMaskReadback? {
        let store: OutlineStore
        var tile = job
        switch backing {
        case .paths(let source):
            let local = scratch.temporary ?? OutlineStore()
            if scratch.temporary != nil { local.reset() }
            scratch.temporary = local
            guard let fill = source.rebuild(job.fill, in: local) else { return nil }
            store = local
            tile.fill = fill
        case .texels(let atlas):
            let local = scratch.raw ?? atlas.makeStore()
            scratch.raw = local
            store = local
        }
        guard store.hasCPURecord(tile.fill.record, hint: tile.fill.hint) else { return nil }
        let coverage = tile.fill.coverage == 4 ? store.texel(tile.fill.record + 3).z : tile.fill.coverage
        let width = Int(tile.rect.z), height = Int(tile.rect.w)
        var pixels = tile.mask(in: store)
        guard pixels.count == width * height else { return nil }
        if size.x != width || size.y != height {
            var part = [UInt8]()
            part.reserveCapacity(size.x * size.y)
            for y in crop.y..<(crop.y + size.y) {
                let start = y * width + crop.x
                part.append(contentsOf: pixels[start..<(start + size.x)])
            }
            pixels = part
        }
        return GlyphMaskReadback(pixels: pixels, width: size.x, height: size.y, coverage: coverage)
    }
}

struct MaskSnapshot: Sendable {
    typealias Key = MaskCache.StableKey

    enum Item: Sendable {
        case bitmap(Key, SIMD2<Int>, [UInt8])
        case deferred(Key, DeferredGlyphMask)

        var key: Key {
            switch self {
            case .bitmap(let key, _, _), .deferred(let key, _): key
            }
        }

        var size: SIMD2<Int> {
            switch self {
            case .bitmap(_, let size, _): size
            case .deferred(_, let mask): mask.size
            }
        }
    }

    var items: [Item] = []

    func entries(budget: Int = MaskCache.budget) -> [MaskCache.SnapshotEntry] {
        var scratch = DeferredGlyphMask.Scratch()
        return entries(budget: budget) { $0.recover(&scratch) }
    }

    /// Filter duplicates and fit the entry before extracting its curves.
    /// A missing path, hint or group is a miss, never an all-zero glyph.
    func entries(budget: Int, recover: (DeferredGlyphMask) -> GlyphMaskReadback?) -> [MaskCache.SnapshotEntry] {
        var remaining = budget
        var seen = Set<Key>()
        var results: [MaskCache.SnapshotEntry] = []
        for item in items {
            guard remaining >= MaskCache.entryBytes else { break }
            let key = item.key
            let size = item.size
            guard key.isRepresentable, !seen.contains(key), size.x >= 0, size.y >= 0,
                  size.x <= GlyphAtlas.atlasSize, size.y <= GlyphAtlas.atlasSize else { continue }
            let count = size.x * size.y * (key.color ? 4 : 1)
            guard count <= remaining - MaskCache.entryBytes else { continue }
            let pixels: [UInt8]
            let coverage: UInt32
            switch item {
            case .bitmap(_, _, let bytes):
                pixels = bytes
                coverage = 0
            case .deferred(_, let job):
                guard !key.color, let mask = recover(job) else { continue }
                pixels = mask.pixels
                coverage = mask.coverage
            }
            guard pixels.count == count,
                  MaskCache.hasInk(width: UInt32(size.x), height: UInt32(size.y), bytes: pixels[...]) else { continue }
            remaining -= MaskCache.entryBytes + count
            seen.insert(key)
            let vertical = DesktopOutlineTile.isVerticalLCDCoverage(coverage)
            let lcd = vertical || DesktopOutlineTile.isHorizontalLCDCoverage(coverage)
            results.append(.init(
                key: key, width: UInt32(size.x), height: UInt32(size.y), left: 0, top: 0,
                lcd: lcd, verticalLcd: vertical, color: key.color, bytes: pixels
            ))
        }
        return results
    }
}
