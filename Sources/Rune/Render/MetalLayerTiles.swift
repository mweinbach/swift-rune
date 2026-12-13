#if canImport(Metal)
@preconcurrency import Metal

/// Tile targets share the layer pool's LRU budget and spare textures.
/// Only a hit or a tile whose pass was actually encoded can be published.
final class MetalLayerTiles {
    struct Record {
        let work: TileWork
        let slot: LayerTextureSlot
        let info: RetainedTileInfo
        let sequence: UInt64
    }

    struct Active {
        var records: [Record]
        var encoded: Bool
    }

    private var serial: UInt64 = 0
    private var retained: [TileKey: Record] = [:]
    private(set) var active: [Int: Active] = [:]

    var count: Int { active.values.reduce(retained.count) { $0 + $1.records.count } }
    var liveCount: Int { active.values.reduce(0) { $0 + $1.records.count } }
    var retainedCount: Int { retained.count }
    var bytes: Int {
        var size = retained.values.reduce(0) { $0 + $1.slot.byteSize }
        for layer in active.values {
            size += layer.records.reduce(0) { $0 + $1.slot.byteSize }
        }
        return size
    }

    func collectGpuResources(into usage: inout GpuResourceUsage) {
        for tile in retained.values { usage.add(tile.slot.texture, to: .layerTargetsRetained) }
        for layer in active.values {
            for tile in layer.records { usage.add(tile.slot.texture, to: .layerTargetsLive) }
        }
    }

    func residentEntries() -> [UInt64: ResidentTileEntry] {
        if active.isEmpty && retained.isEmpty { return [:] }
        var all = retained.values.map { $0.info }
        for layer in active.values {
            for tile in layer.records where layer.encoded || tile.work.runs == nil { all.append(tile.info) }
        }
        return all.residentTileEntries()
    }

    func finish(scope: Int) { active[scope]?.encoded = true }

    func retire(recycle: (LayerTextureSlot) -> Void) {
        guard !active.isEmpty else { return }
        for layer in active.values {
            for tile in layer.records {
                guard layer.encoded || tile.work.runs == nil else {
                    recycle(tile.slot)
                    continue
                }
                // The next frame only needs the texture and its dimensions.
                // Release the potentially large list of dirty draw ranges.
                let hit = TileWork(placement: tile.work.placement, key: tile.work.key, runs: nil)
                retained[tile.info.key] = Record(work: hit, slot: tile.slot, info: tile.info, sequence: tile.sequence)
            }
        }
        active.removeAll(keepingCapacity: true)
    }

    func removeAll() {
        active.removeAll()
        retained.removeAll()
    }

    func trimUnused(frame: UInt64, grace: UInt64) {
        retained = retained.filter { frame &- $0.value.slot.lastUsedFrame < grace }
    }

    @discardableResult
    func drop(where shouldDrop: (RetainedTileInfo) -> Bool,
              recycle: (LayerTextureSlot) -> Void) -> Int {
        var count = 0
        for (key, record) in retained where shouldDrop(record.info) {
            retained.removeValue(forKey: key)
            count += 1
            recycle(record.slot)
        }
        return count
    }

    @discardableResult
    func trim(budget: Int, maximum: Int, recycle: (LayerTextureSlot) -> Void) -> Int {
        guard !retained.isEmpty else { return 0 }
        let records = retained.values.sorted { $0.sequence < $1.sequence }
        let entries = records.map { ($0.slot.lastUsedFrame, $0.info.bytes) }
        let victims = LayerPolicy.evictions(entries, budget: UInt64(max(0, budget)), targetLimit: maximum)
        for i in victims {
            let tile = records[i]
            retained.removeValue(forKey: tile.info.key)
            recycle(tile.slot)
        }
        return victims.count
    }

    struct Result {
        var hidden: [Int] = []
        var nodes: Set<UInt64> = []
        var hits: UInt64 = 0
        var misses: UInt64 = 0
        var evictions: UInt64 = 0
    }

    /// Claim all hits before recycling an old texture for a miss. A partial
    /// allocation rolls that scope back to the ordinary monolithic planner.
    func prepare(scan: LayerScopeScan, instances: [RenderInstance], surfacePositions: [UInt32],
                 monolithic: [UInt64: MonolithicCacheInfo], frame: UInt64, budget: Int,
                 dimension: UInt32, isolate: Bool, bpp: UInt64 = 8, acquire: (SIMD2<UInt32>) -> MTLTexture?,
                 recycle: (LayerTextureSlot) -> Void) -> Result {
        let snapshot = retained.mapValues { $0.info }
        let plan = TiledFramePlan(scan: scan, surfacePositions: surfacePositions, retained: snapshot,
            monolithic: monolithic, budget: UInt64(budget), maxDimension: dimension, bpp: bpp, isolate: isolate)
        var result = Result()
        let allowed = Dictionary(uniqueKeysWithValues: plan.accepted.map { ($0.node, $0) })
        result.evictions += UInt64(drop(where: { info in
            if plan.rejectedNodes.contains(info.key.node) { return true }
            guard let candidate = allowed[info.key.node] else { return false }
            return candidate.signature != info.key.signature ||
                   candidate.grid.tileSize != info.tileSize || candidate.grid.layerSize != info.layerSize
        }, recycle: recycle))
        var held: [TileKey: Record] = [:]
        var work: [(TiledCandidate, [TileWork])] = []
        for candidate in plan.accepted {
            let jobs = candidate.work(instances: instances, scopes: scan.scopes, retained: snapshot)
            guard jobs.count == candidate.grid.visibleCount else { continue }
            for job in jobs where job.runs == nil { held[job.key] = retained.removeValue(forKey: job.key) }
            work.append((candidate, jobs))
        }

        // The unclaimed tiles are dormant. Reserve the visible tiles and
        // monolithic targets together before admitting any new textures.
        result.evictions += UInt64(trim(
            budget: budget - Int(plan.activeBytes), maximum: MAX_RETAINED_TARGETS - plan.activeTargets,
            recycle: recycle))
        for (candidate, jobs) in work {
            var records: [Record] = []
            records.reserveCapacity(jobs.count)
            var hits = 0
            for job in jobs {
                let info: RetainedTileInfo
                let slot: LayerTextureSlot
                if let hit = held[job.key] {
                    info = hit.info
                    slot = LayerTextureSlot(texture: hit.slot.texture, lastUsedFrame: frame)
                    hits += 1
                } else {
                    guard let texture = acquire(job.placement.bucket) else { break }
                    slot = LayerTextureSlot(texture: texture, lastUsedFrame: frame)
                    info = RetainedTileInfo(key: job.key, tileSize: candidate.grid.tileSize,
                        layerSize: candidate.grid.layerSize, contentSize: job.placement.contentSize, bytes: UInt64(slot.byteSize))
                }
                serial &+= 1
                records.append(Record(work: job, slot: slot, info: info, sequence: serial))
            }
            if records.count < jobs.count {
                for record in records where record.work.runs != nil { recycle(record.slot) }
                for job in jobs {
                    if let hit = held[job.key] { retained[job.key] = hit }
                }
                continue
            }
            result.hits += UInt64(hits)
            result.misses += UInt64(records.count - hits)
            result.hidden.append(candidate.layerIndex)
            result.nodes.insert(candidate.node)
            active[candidate.layerIndex] = Active(records: records, encoded: hits == records.count)
        }
        return result
    }
}
#endif
