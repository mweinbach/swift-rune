import RuneMotion

private protocol PoolStorage: AnyObject {
    var bytes: Int { get }
    var largest: Int { get }
    func evictLargest()
    func clear()
}

private final class CaptureBucket<Element>: PoolStorage {
    private var free: [[Element]] = []
    private var largestIndex: Int? { free.indices.max { free[$0].capacity < free[$1].capacity } }
    var count: Int { free.count }
    var bytes: Int { free.reduce(0) { $0 + $1.capacity * MemoryLayout<Element>.stride } }
    var largest: Int { largestIndex.map { free[$0].capacity * MemoryLayout<Element>.stride } ?? 0 }

    func clear() { free = [] }
    func evictLargest() { if let i = largestIndex { free.remove(at: i) } }

    func accept(_ values: [Element], makeRoom: (Int) -> Bool) {
        let size = values.capacity * MemoryLayout<Element>.stride
        guard size > 0, size <= CaptureBufferPool.byteLimit else { return }
        if free.count >= CaptureBufferPool.buffersPerKind {
            guard let i = free.indices.min(by: { free[$0].capacity < free[$1].capacity }),
                  free[i].capacity < values.capacity else { return }
            free.remove(at: i)
        }
        // Keep the original COW allocation until it is checked out. Clearing
        // under the retiring snapshot would eagerly allocate a second buffer.
        if makeRoom(size) { free.append(values) }
    }

    func take(_ minimum: Int) -> [Element] {
        guard minimum > 0 else { return [] }
        let ceiling = max(min(minimum, Int.max / 4) * 4, 64)
        var best: Int?, grow: Int?
        for i in free.indices where free[i].capacity <= ceiling {
            let size = free[i].capacity
            if size >= minimum {
                if best.map({ size < free[$0].capacity }) ?? true { best = i }
            } else if grow.map({ size > free[$0].capacity }) ?? true {
                grow = i
            }
        }
        var result = (best ?? grow).map { free.remove(at: $0) } ?? []
        result.removeAll(keepingCapacity: true)
        result.reserveCapacity(minimum)
        return result
    }

    func takeWarm(ceiling: Int) -> [Element] {
        guard let i = free.indices.min(by: { free[$0].capacity < free[$1].capacity }) else { return [] }
        var result = free.remove(at: i)
        if result.capacity > ceiling {
            result = []
            result.reserveCapacity(ceiling)
        } else {
            result.removeAll(keepingCapacity: true)
        }
        return result
    }
}

/// Capture storage has one shared byte limit across all streams and retains
/// at most two buffers of any single kind.
final class CaptureBufferPool {
    static let buffersPerKind = 2
    static let byteLimit = 512 << 10
    private let instances = CaptureBucket<RenderInstance>()
    private let marks = CaptureBucket<UInt32>()
    private let targets = CaptureBucket<RetainedTargetBinding>()
    private let wheels = CaptureBucket<(NodeId, PresentRect)>()
    private let helps = CaptureBucket<(NodeId, PresentRect, Int, Int?)>()
    private let overlays = CaptureBucket<PresentRect>()
    private let occluders = CaptureBucket<PresentRect>()
    private lazy var buckets: [any PoolStorage] = [instances, marks, targets, wheels, helps, overlays, occluders]
    private var scratch: [HitRegion] = []

    var pooledBytes: Int { buckets.reduce(0) { $0 + $1.bytes } }
    var approxHeapBytes: Int { pooledBytes + scratch.capacity * MemoryLayout<HitRegion>.stride }
    var instanceCount: Int { instances.count }

    private func makeRoom(_ requested: Int) -> Bool {
        while pooledBytes + requested > Self.byteLimit {
            guard let bucket = buckets.max(by: { $0.largest < $1.largest }), bucket.largest > 0 else { return false }
            bucket.evictLargest()
        }
        return true
    }

    func recycle(_ content: RetainedLayerContent) {
        instances.accept(content.instances, makeRoom: makeRoom)
        if let m = content.marks { marks.accept(m, makeRoom: makeRoom) }
        targets.accept(content.targets, makeRoom: makeRoom)
        wheels.accept(content.wheelTargets, makeRoom: makeRoom)
        helps.accept(content.helpTargets, makeRoom: makeRoom)
        overlays.accept(content.overlayLocalRects, makeRoom: makeRoom)
        if content.overlayOccluders.capacity > MAX_OVERLAY_OCCLUDERS {
            var capped: [PresentRect] = []
            capped.reserveCapacity(MAX_OVERLAY_OCCLUDERS)
            occluders.accept(capped, makeRoom: makeRoom)
        } else {
            occluders.accept(content.overlayOccluders, makeRoom: makeRoom)
        }
    }

    func clear() {
        for bucket in buckets { bucket.clear() }
        scratch = []
    }

    func hitRegions(for targets: [RetainedTargetBinding]) -> [HitRegion] {
        scratch.removeAll(keepingCapacity: true)
        scratch.reserveCapacity(targets.count)
        for target in targets {
            scratch.append(HitRegion(target: target.target, generation: target.generation, localRect: target.localRect))
        }
        return scratch
    }

    func takeInstances(_ count: Int) -> [RenderInstance] { instances.take(count) }
    func takeMarks(_ count: Int) -> [UInt32] { marks.take(count) }
    func takeTargets(_ count: Int) -> [RetainedTargetBinding] { targets.take(count) }
    func takeWheels(_ count: Int) -> [(NodeId, PresentRect)] { wheels.take(count) }
    func takeHelps(_ count: Int) -> [(NodeId, PresentRect, Int, Int?)] { helps.take(count) }
    func takeOverlays(_ count: Int) -> [PresentRect] { overlays.take(count) }
    func takeOccluders() -> [PresentRect] { occluders.takeWarm(ceiling: MAX_OVERLAY_OCCLUDERS) }
}
