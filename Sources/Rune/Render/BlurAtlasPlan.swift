import Foundation

public let SMALL_SIGMA_MAX: Float = 1.33
public let DIRECT_SIGMA_MAX: Float = 3
public let MAX_ATLAS_DIM: UInt32 = 8192
public let ATLAS_PARENT_ID: UInt64 = .max
public let ATLAS_BUCKET: UInt32 = 64

/// Full resolution small kernels can be evaluated while compositing. Larger
/// kernels share work targets across every tile at the same nesting depth.
public enum BlurTier: UInt32, Sendable, Equatable {
    case small, direct, reduced
}

public func blurTier(_ sigma: Float, size: SIMD2<UInt32>) -> BlurTier {
    let clamped = max(0.001, layerBlurSigma(sigma))
    if clamped <= SMALL_SIGMA_MAX { return .small }
    if clamped <= DIRECT_SIGMA_MAX { return .direct }
    return BlurAtlasPlan.reducedExtent(size, sigma: clamped) == size ? .direct : .reduced
}

public struct BlurAtlasPlan: Sendable, Equatable {
    public static let maxDimension = MAX_ATLAS_DIM
    #if DEBUG
    @TaskLocal static var limitForTest: UInt32?
    #endif
    public static let gutter: UInt32 = 1
    public static let bucket = ATLAS_BUCKET

    public struct Tile: Sendable, Equatable {
        public let layerIndex: Int
        public let size: SIMD2<UInt32>
        public let position: SIMD2<UInt32>
        public var atlasPos: SIMD2<UInt32> { position }
        public let tier: BlurTier
        public var reducedRect: SIMD4<UInt32>?

        public init(layerIndex: Int, size: SIMD2<UInt32>, position: SIMD2<UInt32>,
                    tier: BlurTier = .small, reducedRect: SIMD4<UInt32>? = nil) {
            self.layerIndex = layerIndex
            self.size = size
            self.position = position
            self.tier = tier
            self.reducedRect = reducedRect
        }

        var rect: SIMD4<Float> {
            SIMD4(Float(position.x), Float(position.y), Float(size.x), Float(size.y))
        }
    }

    public struct Page: Sendable, Equatable {
        public let depth: Int
        public let size: SIMD2<UInt32>
        public let tiles: [Tile]
        public let directExtent: SIMD2<UInt32>?
        public let reducedExtent: SIMD2<UInt32>?

        public init(depth: Int = 0, size: SIMD2<UInt32> = .zero, tiles: [Tile] = [],
                    directExtent: SIMD2<UInt32>? = nil, reducedExtent: SIMD2<UInt32>? = nil) {
            self.depth = depth
            self.size = size
            self.tiles = tiles
            self.directExtent = directExtent
            self.reducedExtent = reducedExtent
        }

        public var reducedTiles: [(Int, SIMD2<UInt32>, SIMD2<UInt32>)] {
            tiles.enumerated().compactMap { slot, tile in
                guard let r = tile.reducedRect else { return nil }
                return (slot, SIMD2(r.x, r.y), SIMD2(r.z, r.w))
            }
        }
        /// At most two direct passes plus a four-stage reduced filter.
        public var blurPasses: Int {
            (directExtent == nil ? 0 : 2) + (reducedExtent == nil ? 0 : 4)
        }
    }

    public private(set) var pages: [Page] = []
    public var blurPasses: Int { pages.reduce(0) { $0 + $1.blurPasses } }
    public var tileCount: Int { pages.reduce(0) { $0 + $1.tiles.count } }
    public var isEmpty: Bool { pages.isEmpty }
    public var totalTiles: Int { tileCount }
    public init() {}
    public init(pages: [Page]) { self.pages = pages }

    /// Independent maxima across all pages. A composite-only plan needs
    /// neither target, and a direct batch uses just the primary texture.
    public func scratchNeeds() -> (primary: SIMD2<UInt32>?, work: SIMD2<UInt32>?) {
        func union(_ a: SIMD2<UInt32>?, _ b: SIMD2<UInt32>?) -> SIMD2<UInt32>? {
            guard let a else { return b }
            guard let b else { return a }
            return SIMD2(max(a.x, b.x), max(a.y, b.y))
        }
        var primary: SIMD2<UInt32>?, work: SIMD2<UInt32>?
        for page in pages {
            primary = union(primary, page.directExtent)
            work = union(work, page.reducedExtent)
        }
        return (union(primary, work), work)
    }

    /// Geometry-only packing uses the same shelf search as a live scene.
    /// Give each input an ordinal so duplicate tags cannot discard a tile.
    fileprivate static func geometry(_ items: [PackInput], depth: Int, cap: UInt32) -> [Page] {
        guard cap > 0 else { return [] }
        let accepted = items.filter {
            $0.width > 0 && $0.height > 0 && $0.width <= cap && $0.height <= cap
        }.sorted { $0.layerIndex < $1.layerIndex }
        let inputs = accepted.enumerated().map { i, item in
            Input(index: i, size: SIMD2(item.width, item.height), tier: .small)
        }
        var result = Self()
        result.append(inputs, depth: depth, cap: cap, scopes: [])
        return result.pages.map { page in
            let tiles = page.tiles.map {
                Tile(layerIndex: accepted[$0.layerIndex].layerIndex, size: $0.size,
                     position: $0.position, tier: $0.tier)
            }
            return Page(depth: depth, size: page.size, tiles: tiles, directExtent: nil, reducedExtent: nil)
        }
    }

    fileprivate static func reducedLayout(_ items: [PackInput], cap: UInt32)
        -> (tiles: [(Int, SIMD2<UInt32>, SIMD2<UInt32>)], size: SIMD2<UInt32>)? {
        guard !items.isEmpty, items.allSatisfy({
            $0.width > 0 && $0.height > 0 && $0.width <= cap && $0.height <= cap
        }) else { return nil }
        let inputs = items.map {
            Input(index: $0.layerIndex, size: SIMD2($0.width, $0.height), tier: .reduced)
        }
        let packed = bestPage(inputs.sorted(by: Input.order), cap: cap)
        guard packed.tiles.count == inputs.count else { return nil }
        let tiles = packed.tiles.sorted { $0.layerIndex < $1.layerIndex }
        return (tiles.map { ($0.layerIndex, $0.position, $0.size) }, packed.size)
    }

    fileprivate struct Input: Sendable {
        let index: Int
        let size: SIMD2<UInt32>
        let tier: BlurTier

        static func order(_ a: Self, _ b: Self) -> Bool {
            if a.size.y != b.size.y { return a.size.y > b.size.y }
            if a.size.x != b.size.x { return a.size.x > b.size.x }
            return a.index < b.index
        }
    }

    static func reducedExtent(_ size: SIMD2<UInt32>, sigma: Float) -> SIMD2<UInt32> {
        let reduction = min(max(layerBlurSigma(sigma) / 3, 1), 8)
        func axis(_ px: UInt32) -> UInt32 {
            UInt32(exactly: ceilf(Float(px) / reduction)) ?? .max
        }
        return SIMD2(axis(size.x), axis(size.y))
    }

    private static func bucketed(_ value: UInt32, cap: UInt32) -> UInt32 {
        bucketDim(value, maxDim: cap)
    }

    private struct Packed {
        var tiles: [Tile] = []
        var size: SIMD2<UInt32> = .zero
        var area: UInt64 { UInt64(size.x) * UInt64(size.y) }
    }

    /// Height-ordered shelf packing. A tile that does not fit the current
    /// shelf need not prevent a later, narrower tile from filling its tail.
    private static func pack(_ items: [Input], width: UInt32, cap: UInt32) -> Packed {
        var cursor = SIMD2<UInt32>.zero
        var height: UInt32 = 0
        var result = Packed()
        result.tiles.reserveCapacity(items.count)
        for input in items {
            guard input.size.x <= width, input.size.y <= cap else { continue }
            if input.size.x > width - cursor.x {
                let nextY = UInt64(cursor.y) + UInt64(height) + UInt64(gutter)
                guard nextY + UInt64(input.size.y) <= UInt64(cap) else { continue }
                cursor = SIMD2(0, UInt32(nextY))
                height = 0
            }
            let end = cursor &+ input.size
            guard end.y <= cap else { continue }
            result.tiles.append(Tile(layerIndex: input.index, size: input.size,
                                     position: cursor, tier: input.tier))
            height = max(height, input.size.y)
            result.size.x = max(result.size.x, end.x)
            result.size.y = max(result.size.y, end.y)
            cursor.x = end.x == width ? width : end.x + gutter
        }
        result.size = SIMD2(bucketed(result.size.x, cap: cap), bucketed(result.size.y, cap: cap))
        return result
    }

    private static func bestPage(_ sorted: [Input], cap: UInt32) -> Packed {
        if sorted.count <= 1 { return pack(sorted, width: cap, cap: cap) }
        var maxWidth: UInt32 = 1
        var area: Double = 0
        for item in sorted {
            maxWidth = max(maxWidth, item.size.x)
            area += (Double(item.size.x) + Double(gutter)) * (Double(item.size.y) + Double(gutter))
        }
        let square = min(cap, UInt32(exactly: sqrt(area).rounded(.up)) ?? .max)
        let step = UInt64(maxWidth) + UInt64(gutter)
        let base = max(1, Int(UInt64(square) / step))
        var widths: [UInt32] = []
        func add(_ width: UInt32) {
            let w = bucketed(max(width, maxWidth), cap: cap)
            if !widths.contains(w) { widths.append(w) }
        }
        add(square)
        for delta in -3...4 {
            let width = UInt64(max(1, base + delta)) * step - UInt64(gutter)
            add(min(cap, UInt32(clamping: width)))
        }
        add(cap)
        var best = Packed()
        for width in widths {
            let candidate = pack(sorted, width: width, cap: cap)
            if candidate.tiles.count > best.tiles.count ||
                (candidate.tiles.count == best.tiles.count && candidate.area < best.area) {
                best = candidate
            }
        }
        return best
    }

    private mutating func append(_ inputs: [Input], depth: Int, cap: UInt32, scopes: [LayerPlanScope]) {
        var remaining = inputs.sorted(by: Input.order)
        while !remaining.isEmpty {
            var packed = Self.bestPage(remaining, cap: cap)
            guard !packed.tiles.isEmpty else { break }
            packed.tiles.sort { $0.layerIndex < $1.layerIndex }
            var direct = SIMD2<UInt32>.zero
            var reduced: [Input] = []
            for (slot, tile) in packed.tiles.enumerated() {
                switch tile.tier {
                case .small: break
                case .direct:
                    direct.x = max(direct.x, tile.position.x + tile.size.x)
                    direct.y = max(direct.y, tile.position.y + tile.size.y)
                case .reduced:
                    let dims = Self.reducedExtent(tile.size, sigma: scopes[tile.layerIndex].blur)
                    reduced.append(Input(index: slot, size: dims, tier: .reduced))
                }
            }
            let work = Self.bestPage(reduced.sorted(by: Input.order), cap: cap)
            if work.tiles.count == reduced.count {
                for tile in work.tiles {
                    packed.tiles[tile.layerIndex].reducedRect = SIMD4(tile.position.x, tile.position.y,
                                                                     tile.size.x, tile.size.y)
                }
                let scratch = SIMD2(Self.bucketed(direct.x, cap: cap), Self.bucketed(direct.y, cap: cap))
                pages.append(Page(depth: depth, size: packed.size, tiles: packed.tiles,
                                  directExtent: direct == .zero ? nil : scratch,
                                  reducedExtent: reduced.isEmpty ? nil : work.size))
            } else if packed.tiles.count > 1 {
                // Repacking a reduced layout can change the order of shelves.
                // Split rather than admitting a tile without its full work area.
                let split = packed.tiles.count / 2
                for part in [packed.tiles[..<split], packed.tiles[split...]] {
                    append(part.map { Input(index: $0.layerIndex, size: $0.size, tier: $0.tier) },
                           depth: depth, cap: cap, scopes: scopes)
                }
            }
            if packed.tiles.count == remaining.count { break }
            let placed = Set(packed.tiles.map(\.layerIndex))
            remaining.removeAll { placed.contains($0.index) }
        }
    }

    /// Temporary planning arrays belong to the renderer, not to the plan
    /// retained by an in-flight batch. Rest releases all high-water capacity.
    struct Scratch: Sendable {
        fileprivate var blocked = [Bool]()
        fileprivate var accepted = [Input?]()
        fileprivate var depths = [Int]()
        fileprivate var byDepth = [[Input]]()

        var cpuBytes: Int {
            DamageMemory.bytes(blocked) + DamageMemory.bytes(accepted) + DamageMemory.bytes(depths)
                + DamageMemory.bytes(byDepth) + byDepth.reduce(0) { $0 + DamageMemory.bytes($1) }
        }

        fileprivate mutating func prepare(_ count: Int) {
            blocked.removeAll(keepingCapacity: true)
            accepted.removeAll(keepingCapacity: true)
            depths.removeAll(keepingCapacity: true)
            blocked.append(contentsOf: repeatElement(false, count: count))
            accepted.append(contentsOf: repeatElement(nil, count: count))
            depths.append(contentsOf: repeatElement(0, count: count))
            for depth in byDepth.indices { byDepth[depth].removeAll(keepingCapacity: true) }
        }
    }

    public init(scopes: [LayerPlanScope], effects: [UInt32] = [], surfacePositions: [UInt32] = [],
                maxDimension: UInt32 = Self.maxDimension, isolate: Bool = true) {
        var scratch = Scratch()
        self.init(scopes: scopes, effects: effects, surfacePositions: surfacePositions, maxDimension: maxDimension,
                  isolate: isolate, scratch: &scratch)
    }

    init(scopes: [LayerPlanScope], effects: [UInt32] = [], surfacePositions: [UInt32] = [],
         maxDimension: UInt32 = Self.maxDimension, isolate: Bool = true, scratch: inout Scratch) {
        #if DEBUG
        let cap = min(Self.maxDimension, maxDimension, Self.limitForTest ?? .max)
        #else
        let cap = min(Self.maxDimension, maxDimension)
        #endif
        guard isolate, cap > 0, scopes.contains(where: { $0.planned == .inline && $0.blur > 0 && $0.blur.isFinite }) else { return }
        // Propagate ancestor exclusions once, then decide descendants before
        // parents so a nested blur can act as a single atlas composite.
        scratch.prepare(scopes.count)
        for (index, scope) in scopes.enumerated() {
            if let parent = scope.parent {
                scratch.blocked[index] = parent < 0 || parent >= index || scratch.blocked[parent] ||
                    scopes[parent].planned != .inline || scopes[parent].blend == .plusLighter
            }
        }
        for index in scopes.indices.reversed() where !scratch.blocked[index] {
            let item = scopes[index]
            guard item.planned == .inline, item.blur > 0, item.blur.isFinite,
                  item.cache == nil, !item.shader, item.fadeStops == nil,
                  item.blend == .sourceOver, item.blendMode == .normal,
                  item.transform == nil, item.inlineCutout == .none,
                  item.end > item.begin,
                  !effects.contains(where: { $0 > item.begin && $0 < item.end }),
                  !surfacePositions.contains(where: { $0 > item.begin && $0 <= item.end }) else { continue }
            let rect = LayerPlannerConstants.rectOf(item.edges)
            guard rect.z >= 1, rect.w >= 1, rect.z <= Float(cap), rect.w <= Float(cap),
                  rect.x.isFinite, rect.y.isFinite else { continue }
            var j = index + 1
            var valid = true
            while j < scopes.count && scopes[j].begin < item.end {
                let child = scopes[j]
                guard child.end < item.end else { valid = false; break }
                if scratch.accepted[j] != nil {
                    j += 1
                    while j < scopes.count && scopes[j].begin < child.end { j += 1 }
                    continue
                }
                if child.planned != .hidden && !(child.cache == nil && !child.shader &&
                    child.opacity == 1 && child.blend == .sourceOver && child.blendMode == .normal &&
                    !child.isolated && child.blur == 0 && child.fade.w == 0 && child.fadeStops == nil &&
                    CpuBootBin.Bins.isScissorClip(child.clip, fade: child.fade) &&
                    child.transform == nil && child.hole.w == 0 && child.inlineCutout == .none) {
                    valid = false
                    break
                }
                j += 1
            }
            guard valid else { continue }
            let size = SIMD2(UInt32(rect.z), UInt32(rect.w))
            scratch.accepted[index] = Input(index: index, size: size, tier: blurTier(item.blur, size: size))
        }
        var used = 0
        for (index, item) in scopes.enumerated() where !scratch.blocked[index] {
            if let parent = item.parent { scratch.depths[index] = scratch.depths[parent] + (scratch.accepted[parent] == nil ? 0 : 1) }
            guard let input = scratch.accepted[index] else { continue }
            let depth = scratch.depths[index]
            if depth == scratch.byDepth.count { scratch.byDepth.append([]) }
            scratch.byDepth[depth].append(input)
            used = max(used, depth + 1)
        }
        for depth in (0..<used).reversed() {
            append(scratch.byDepth[depth], depth: depth, cap: cap, scopes: scopes)
        }
    }
}

/// A physical tile supplied by a renderer without a Swift view tree.
public struct PackInput: Sendable, Equatable {
    public var layerIndex: Int
    public var width: UInt32
    public var height: UInt32

    public init(layerIndex: Int, width: UInt32, height: UInt32) {
        self.layerIndex = layerIndex
        self.width = width
        self.height = height
    }
}

public typealias PackedTile = BlurAtlasPlan.Tile
public typealias PackedPage = BlurAtlasPlan.Page

public func bucketDim(_ px: UInt32, maxDim: UInt32) -> UInt32 {
    let step = UInt64(ATLAS_BUCKET)
    let rounded = (UInt64(max(1, px)) + step - 1) / step * step
    return min(maxDim, UInt32(clamping: rounded))
}

public func packDepthPages(_ items: [PackInput], depth: Int, maxDim: UInt32) -> [PackedPage] {
    BlurAtlasPlan.geometry(items, depth: depth, cap: maxDim)
}

public func packReducedLayout(_ items: [PackInput], maxDim: UInt32)
    -> (tiles: [(Int, SIMD2<UInt32>, SIMD2<UInt32>)], size: SIMD2<UInt32>)? {
    BlurAtlasPlan.reducedLayout(items, cap: maxDim)
}

/// Grow only overflowing axes. Retained area is bounded by both four times
/// the requested area and twice the viewport, without cutting into the need.
public func atlasPageSize(have: SIMD2<UInt32>?, need: SIMD2<UInt32>, maxDim: UInt32,
                          viewport: SIMD2<UInt32>) -> SIMD2<UInt32> {
    guard let have else { return need }
    func area(_ size: SIMD2<UInt32>, times n: UInt64 = 1) -> UInt64 {
        let product = (UInt64(size.x) * UInt64(size.y)).multipliedReportingOverflow(by: n)
        return product.overflow ? .max : product.partialValue
    }
    var limit = area(need, times: 4)
    if viewport.x != 0 && viewport.y != 0 {
        limit = min(limit, max(area(need), area(viewport, times: 2)))
    }
    func grow(_ old: UInt32, _ required: UInt32) -> UInt32 {
        let next = old < required ? max(required, UInt32(clamping: UInt64(old) * 2)) : old
        return min(next, maxDim)
    }
    let grown = SIMD2(grow(have.x, need.x), grow(have.y, need.y))
    return area(grown) <= limit ? grown : need
}
