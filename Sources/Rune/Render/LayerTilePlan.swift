import Foundation

struct TiledCandidate: Sendable, Equatable {
    let layerIndex: Int
    let node: UInt64
    let signature: UInt64
    let grid: TileGrid
    let hasContents: Bool
    let complete: Bool

    func key(_ tile: TilePlacement) -> TileKey {
        TileKey(node: node, signature: signature, col: tile.col, row: tile.row)
    }
}

struct MonolithicCacheInfo: Sendable, Equatable {
    let signature: UInt64
    let bytes: UInt64
}

/// One budget shared by existing visible textures, oversized cached
/// scopes, new monolithic caches and caches that only fit as visible tiles.
struct TiledFramePlan: Sendable {
    private(set) var accepted: [TiledCandidate] = []
    private(set) var rejectedNodes: Set<UInt64> = []
    private(set) var reservedBytes: UInt64 = 0
    private(set) var reservedTargets = 0
    private(set) var activeBytes: UInt64 = 0
    private(set) var activeTargets = 0

    static func scopeIsTileable(index: Int, plan: [LayerPlanScope], effects: [UInt32],
                                surfacePositions: [UInt32]) -> Bool {
        let layer = plan[index]
        guard !effects.contains(where: { $0 > layer.begin && $0 < layer.end }),
              !surfacePositions.contains(where: { $0 > layer.begin && $0 <= layer.end }) else { return false }
        for child in plan[(index + 1)...] {
            if child.begin > layer.end { break }
            if child.end >= layer.end { return false }
            if child.planned == .hidden { continue }
            guard child.cache == nil, !child.shader, !child.isolated, child.opacity == 1,
                  child.blend == .sourceOver, child.blendMode == .normal, child.blur == 0,
                  child.fade.w == 0, CpuBootBin.Bins.isScissorClip(child.clip, fade: child.fade),
                  child.transform == nil, child.hole.w == 0 else { return false }
        }
        return true
    }

    init() {}

    init(scan: LayerScopeScan, surfacePositions: [UInt32], retained: [TileKey: RetainedTileInfo],
         monolithic: [UInt64: MonolithicCacheInfo], budget: UInt64, maxDimension: UInt32,
         bpp: UInt64, isolate: Bool = true, targetLimit: Int = MAX_RETAINED_TARGETS) {
        guard isolate, bpp > 0, targetLimit > 0, let tileSize = TileGrid.effectiveTileSize(maxDimension: maxDimension) else { return }
        let scopes = scan.scopes
        var blocked = Set<Int>()
        var claimed = Set<UInt64>()
        var usedBytes: UInt64 = 0
        var usedTargets = 0
        var oversized: [Int] = []
        var regular: [Int] = []
        for (index, scope) in scopes.enumerated() {
            if scope.planned != .inline || scope.parent.map(blocked.contains) == true {
                blocked.insert(index)
                continue
            }
            guard let (node, signature) = scope.cache else { continue }
            let dims = LayerPlannerConstants.bucketOf(LayerPlannerConstants.rectOf(scope.edges))
            if dims.width == 0 || dims.height == 0 { continue }
            if let hit = monolithic[node], hit.signature == signature,
               hit.bytes <= budget - usedBytes && usedTargets < targetLimit {
                usedBytes += hit.bytes
                usedTargets += 1
                blocked.insert(index)
                claimed.insert(node)
                continue
            }
            if dims.bucket.x > maxDimension || dims.bucket.y > maxDimension {
                oversized.append(index)
            } else {
                regular.append(index)
            }
        }

        let retainedNodes = Set(retained.keys.map(\.node))
        for (indices, mustTile) in [(oversized, true), (regular, false)] {
            for index in indices {
                let layer = scopes[index]
                guard let (node, signature) = layer.cache, !claimed.contains(node) else { continue }
                var ancestor = layer.parent
                while let current = ancestor, !blocked.contains(current) { ancestor = scopes[current].parent }
                if ancestor != nil { continue }
                let hasContents = layer.begin + 1 < layer.end
                let remainingBytes = budget - usedBytes
                let remainingTargets = targetLimit - usedTargets
                if !mustTile {
                    if !hasContents {
                        guard retainedNodes.contains(node) else { continue }
                    } else {
                        let bucket = LayerPlannerConstants.bucketOf(LayerPlannerConstants.rectOf(layer.edges)).bucket
                        let pixels = UInt64(bucket.x) * UInt64(bucket.y)
                        if pixels <= remainingBytes / bpp && remainingTargets > 0 {
                            usedBytes += pixels * bpp
                            usedTargets += 1
                            if retainedNodes.contains(node) { rejectedNodes.insert(node) }
                            continue
                        }
                    }
                }
                guard layer.blur == 0, !layer.shader, layer.transform == nil, !layer.free,
                      layer.blend == .sourceOver, layer.blendMode == .normal,
                      Self.scopeIsTileable(index: index, plan: scopes,
                                           effects: scan.effects, surfacePositions: surfacePositions),
                      let grid = TileGrid.compute(edges: layer.edges, visible: layer.vis, tileSize: tileSize)
                else {
                    rejectedNodes.insert(node)
                    continue
                }
                let admission = TileAdmission.evaluate(node: node, signature: signature, grid: grid,
                    hasContents: hasContents, bpp: bpp, retained: retained,
                    remainingBytes: remainingBytes, remainingTargets: remainingTargets)
                switch admission {
                case .fallback:
                    rejectedNodes.insert(node)
                case .admit(let bytes, let count, _, _, let complete):
                    accepted.append(TiledCandidate(layerIndex: index, node: node, signature: signature,
                                                   grid: grid, hasContents: hasContents, complete: complete))
                    claimed.insert(node)
                    blocked.insert(index)
                    let chargedBytes = min(bytes, remainingBytes), chargedTargets = min(count, remainingTargets)
                    usedBytes += chargedBytes
                    usedTargets += chargedTargets
                    reservedBytes += chargedBytes
                    reservedTargets += chargedTargets
                }
            }
        }
        activeBytes = usedBytes
        activeTargets = usedTargets
        accepted.sort { $0.layerIndex < $1.layerIndex }
        rejectedNodes.subtract(accepted.map(\.node))
    }
}

extension Sequence where Element == RetainedTileInfo {
    /// Build a sorted, row-major residency index after the GPU cache has
    /// settled. A stale signature or dimension must never certify a hit.
    func residentTileEntries() -> [UInt64: ResidentTileEntry] {
        var result: [UInt64: ResidentTileEntry] = [:]
        for tile in self {
            let key = tile.key
            if let prior = result[key.node] {
                guard prior.signature == key.signature, prior.tileSize == tile.tileSize,
                      prior.layerSize == tile.layerSize else { continue }
            } else {
                result[key.node] = ResidentTileEntry(signature: key.signature, tileSize: tile.tileSize,
                    layerSize: tile.layerSize, coordinates: [])
            }
            result[key.node]?.coordinates.append(key.coordinate)
        }
        for key in result.keys { result[key]?.coordinates.sort() }
        return result
    }
}

/// A nil run list is a retained hit. An empty run list is a dirty tile
/// containing no ink, which must still be cleared to transparent.
struct TileWork: Sendable {
    let placement: TilePlacement
    let key: TileKey
    let runs: [TileDrawRun]?
}

extension TiledCandidate {
    func work(instances: [RenderInstance], scopes: [LayerPlanScope],
              retained: [TileKey: RetainedTileInfo]) -> [TileWork] {
        var dirty: [TilePlacement] = []
        var jobs: [TileWork] = []
        var dirtyIndices: [Int] = []
        jobs.reserveCapacity(grid.visibleCount)
        for placement in grid.visibleTiles() {
            let id = key(placement)
            if retained[id]?.matches(grid, placement: placement) != true {
                if !hasContents { continue }
                dirty.append(placement)
                dirtyIndices.append(jobs.count)
            }
            jobs.append(TileWork(placement: placement, key: id, runs: nil))
        }
        if dirty.isEmpty { return jobs }
        let ranges = grid.dirtyRuns(instances: instances, plan: scopes, layerIndex: layerIndex, dirty: dirty)
        for (i, index) in dirtyIndices.enumerated() {
            jobs[index] = TileWork(placement: dirty[i], key: jobs[index].key, runs: ranges[i])
        }
        return jobs
    }
}
