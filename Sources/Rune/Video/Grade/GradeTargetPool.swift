/// Memory and reuse counters for the grading pass's intermediate targets.
public struct TargetPoolStats: Sendable, Equatable {
    public internal(set) var allocatedBytes: UInt64 = 0
    public internal(set) var inUseBytes: UInt64 = 0
    public internal(set) var budgetBytes: UInt64 = 0
    public internal(set) var totalTextures = 0
    public internal(set) var acquisitions: UInt64 = 0
    public internal(set) var cacheHits: UInt64 = 0
    public internal(set) var allocations: UInt64 = 0
    public internal(set) var evictions: UInt64 = 0
    public var idleBytes: UInt64 { allocatedBytes - min(allocatedBytes, inUseBytes) }

    public init() {}
}

public func targetByteSize(width: UInt32, height: UInt32, format: GpuTextureFormat) -> UInt64 {
    let bpp = UInt64(format.blockCopySize(aspect: .all) ?? 8)
    let (bytes, overflow) = (UInt64(width) * UInt64(height)).multipliedReportingOverflow(by: bpp)
    return overflow ? UInt64.max : bytes
}

internal func gradeAdd(_ value: UInt64, _ increment: UInt64 = 1) -> UInt64 {
    value + min(UInt64.max - value, increment)
}

/// Stable indices refer to live resources in the current frame. Eviction
/// leaves a hole instead of moving a target which is still bound. A caller
/// supplies the allocator so the same pool can own native or software targets.
public final class TargetPool<Resource> {
    private struct Descriptor: Equatable {
        let width: UInt32
        let height: UInt32
        let format: GpuTextureFormat
    }

    private struct Entry {
        let descriptor: Descriptor
        let bytes: UInt64
        let resource: Resource
        var lastUsed: UInt64
        var inUse: Bool
    }

    private var slots: [Entry?] = []
    private var generation: UInt64 = 0
    private var maxIdleFrames = DEFAULT_MAX_IDLE_FRAMES
    public private(set) var stats = TargetPoolStats()
    public var budgetBytes: UInt64 { stats.budgetBytes }

    public init(budgetBytes: UInt64 = DEFAULT_TARGET_POOL_BUDGET) {
        stats.budgetBytes = budgetBytes
    }

    public func setBudgetBytes(_ bytes: UInt64) {
        stats.budgetBytes = bytes
        evictIdle(until: bytes)
    }

    public func setMaxIdleFrames(_ frames: UInt64) { maxIdleFrames = frames }

    public func acquireOne(width: UInt32, height: UInt32, format: GpuTextureFormat,
                           create: () throws -> Resource) throws -> Int {
        guard width > 0 && height > 0 else { throw GradeError.zeroDimensions }
        let wanted = Descriptor(width: width, height: height, format: format)
        let bytes = targetByteSize(width: width, height: height, format: format)
        stats.acquisitions = gradeAdd(stats.acquisitions)
        var hit: Int?
        var newest: UInt64 = 0
        for i in slots.indices {
            guard let entry = slots[i], !entry.inUse, entry.descriptor == wanted,
                  entry.lastUsed >= newest else { continue }
            newest = entry.lastUsed
            hit = i
        }
        if let hit {
            slots[hit]?.lastUsed = generation
            slots[hit]?.inUse = true
            stats.inUseBytes = gradeAdd(stats.inUseBytes, bytes)
            stats.cacheHits = gradeAdd(stats.cacheHits)
            return hit
        }
        let required = gradeAdd(stats.inUseBytes, bytes)
        guard required <= budgetBytes, bytes <= budgetBytes - stats.inUseBytes else {
            throw GradeError.poolBudgetExceeded(required: required, budget: budgetBytes)
        }
        evictIdle(until: budgetBytes - bytes, prefer: wanted)
        let entry = try Entry(descriptor: wanted, bytes: bytes, resource: create(), lastUsed: generation, inUse: true)
        stats.allocatedBytes = gradeAdd(stats.allocatedBytes, bytes)
        stats.inUseBytes = gradeAdd(stats.inUseBytes, bytes)
        stats.totalTextures += 1
        stats.allocations = gradeAdd(stats.allocations)
        if let hole = slots.firstIndex(where: { $0 == nil }) {
            slots[hole] = entry
            return hole
        }
        slots.append(entry)
        return slots.count - 1
    }

    public func acquirePair(width: UInt32, height: UInt32, format: GpuTextureFormat,
                            create: () throws -> Resource) throws -> [Int] {
        let a = try acquireOne(width: width, height: height, format: format, create: create)
        do {
            let b = try acquireOne(width: width, height: height, format: format, create: create)
            return [a, b]
        } catch {
            releaseAll()
            throw error
        }
    }

    public func texture(_ slot: Int) -> Resource? {
        slots.indices.contains(slot) ? slots[slot]?.resource : nil
    }

    public func view(_ slot: Int) -> Resource? { texture(slot) }

    public func releaseAll() {
        generation = gradeAdd(generation)
        stats.inUseBytes = 0
        for i in slots.indices {
            guard let entry = slots[i] else { continue }
            slots[i]?.inUse = false
            if generation - entry.lastUsed > maxIdleFrames { evict(i) }
        }
        evictIdle(until: budgetBytes)
    }

    public func clear() {
        stats.evictions = gradeAdd(stats.evictions, UInt64(stats.totalTextures))
        stats.totalTextures = 0
        stats.allocatedBytes = 0
        stats.inUseBytes = 0
        slots.removeAll()
    }

    private func evict(_ index: Int) {
        guard let entry = slots[index], !entry.inUse else { return }
        stats.allocatedBytes -= entry.bytes
        stats.totalTextures -= 1
        stats.evictions = gradeAdd(stats.evictions)
        slots[index] = nil
    }

    private func evictIdle(until target: UInt64, prefer: Descriptor? = nil) {
        while stats.allocatedBytes > target {
            var victim: Int?
            var best: (Int, UInt64)?
            for i in slots.indices {
                guard let item = slots[i], !item.inUse else { continue }
                let rank = (item.descriptor == prefer ? 1 : 0, item.lastUsed)
                if let best, best <= rank { continue }
                best = rank
                victim = i
            }
            guard let victim else { break }
            evict(victim)
        }
    }
}
