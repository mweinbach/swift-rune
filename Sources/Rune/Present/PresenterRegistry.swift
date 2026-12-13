func dedupFences(_ fences: [ResourceFence]) -> [ResourceFence] {
    guard fences.count > 1 else { return fences }
    for index in 1..<fences.count where fences[index - 1] >= fences[index] {
        return Set(fences).sorted()
    }
    return fences
}

/// Resources can be pinned by both present history and in-flight GPU work.
/// An identifier becomes reclaimable only when its final reference is retired.
public struct FenceTracker: Sendable {
    private var counts: [ResourceFence: UInt32] = [:]

    public init() {}

    public mutating func pinMany(_ fences: [ResourceFence]) {
        for fence in fences { counts[fence] = presentAdding(counts[fence] ?? 0) }
    }

    public mutating func unpinMany(_ fences: [ResourceFence], released: inout [ResourceFence]) {
        for fence in fences {
            guard let count = counts[fence] else { continue }
            if count <= 1 {
                counts.removeValue(forKey: fence)
                released.append(fence)
            } else {
                counts[fence] = count - 1
            }
        }
        if counts.isEmpty && counts.capacity > 64 { counts = [:] }
    }

    public mutating func clear(released: inout [ResourceFence]) {
        released.append(contentsOf: counts.keys)
        released = dedupFences(released)
        counts.removeAll(keepingCapacity: counts.capacity <= 64)
    }

    public var activeCount: Int { counts.count }
    public func refCount(_ fence: ResourceFence) -> UInt32 { counts[fence] ?? 0 }
}

public struct TargetRegistry: Sendable {
    private var layers: [RetainedLayerId: TargetGeneration] = [:]
    private var targets: [TargetId: TargetGeneration] = [:]

    public init() {}

    public func checkLayer(_ layer: RetainedLayerId, expected: TargetGeneration) throws(HitRejectReason) {
        guard let current = layers[layer] else { throw .layerRemoved(layer: layer, expected: expected) }
        guard current == expected else {
            throw .staleLayerGeneration(layer: layer, expected: expected, current: current)
        }
    }

    public func checkTarget(_ target: TargetId, expected: TargetGeneration) throws(HitRejectReason) {
        guard let current = targets[target] else { throw .targetRemoved(target: target, expected: expected) }
        guard current == expected else {
            throw .staleTargetGeneration(target: target, expected: expected, current: current)
        }
    }

    mutating func clear() {
        layers.removeAll(keepingCapacity: true)
        targets.removeAll(keepingCapacity: true)
    }

    mutating func registerLayer(_ id: RetainedLayerId, generation: TargetGeneration, hitRegions: [HitRegion]) {
        layers[id] = generation
        for region in hitRegions { targets[region.target] = region.generation }
    }

    mutating func unregisterLayer(_ id: RetainedLayerId, generation: TargetGeneration, hitRegions: [HitRegion]) {
        if layers[id] == generation { layers.removeValue(forKey: id) }
        for region in hitRegions where targets[region.target] == region.generation {
            targets.removeValue(forKey: region.target)
        }
    }

    var approxHeapBytes: Int {
        layers.capacity * (MemoryLayout<RetainedLayerId>.stride + MemoryLayout<TargetGeneration>.stride)
        + targets.capacity * (MemoryLayout<TargetId>.stride + MemoryLayout<TargetGeneration>.stride)
    }
}

/// Swift dictionaries use copy-on-write sharing for both inline and worker snapshots.
public typealias SelectedTargets = TargetRegistry
