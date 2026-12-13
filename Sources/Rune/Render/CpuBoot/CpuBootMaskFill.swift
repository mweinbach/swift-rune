import Foundation

/// Mask bytes remain checked out until the atlas finishes copying them.
/// The generation excludes late returns after a window gives its memory back.
final class CpuBootFillScratch: @unchecked Sendable {
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var free = [[UInt8]]()
    private var peak = 0
    private var hits = 0

    struct Stats: Sendable {
        var buffers: Int
        var bytes: Int
        var hits: Int
    }

    var stats: Stats {
        lock.withLock {
            Stats(buffers: free.reduce(0) { $0 + ($1.capacity > 0 ? 1 : 0) },
                  bytes: free.reduce(free.capacity * MemoryLayout<[UInt8]>.stride) { $0 + $1.capacity },
                  hits: hits)
        }
    }

    fileprivate func take(_ count: Int) -> (masks: [[UInt8]], generation: UInt64) {
        lock.withLock {
            peak = max(peak, count)
            if !free.isEmpty { hits &+= 1 }
            var masks = [[UInt8]]()
            swap(&masks, &free)
            if masks.count > count {
                masks.removeLast(masks.count - count)
            } else if masks.count < count {
                masks.append(contentsOf: repeatElement([], count: count - masks.count))
            }
            return (masks, generation)
        }
    }

    fileprivate func put(_ masks: inout [[UInt8]], groups: [[UInt32]], generation: UInt64) {
        for group in groups {
            for (offset, index) in group.enumerated() {
                // Additional x phases are uncommon. Don't pin a large mask or
                // an arbitrarily wide phase group just because it ran once.
                let i = Int(index)
                let keep = offset < 8 && masks[i].capacity <= 4096
                masks[i].removeAll(keepingCapacity: keep)
            }
        }
        lock.withLock {
            if self.generation == generation, free.count <= masks.count {
                swap(&free, &masks)
            }
        }
    }

    func trimUnused() {
        lock.withLock {
            if peak == 0 {
                generation &+= 1
                free = []
            } else if free.capacity > peak * 2 {
                // take() already trimmed the count. Array(slice) can still
                // share a burst-sized allocation when the slice is now full.
                free = free.prefix(peak).map { $0 }
            }
            peak = 0
        }
    }

    func releaseAll() {
        lock.withLock {
            generation &+= 1
            peak = 0
            free = []
        }
    }
}

/// Shares outline scanlines between x phases and gives the largest groups to workers first.
/// The atlas holds the curve store stable until all participants have joined.
final class CpuBootMaskBatch: @unchecked Sendable {
    let fills: [QueuedOutlineFill]
    let groups: [[UInt32]]
    let texels: UInt64
    var requestedThreads: Int { max(1, min(groups.count, Int((texels + 1_499) / 1_500))) }
    private let lock = NSLock()
    private let scratch: CpuBootFillScratch?
    private let generation: UInt64
    private var next = 0
    private var completed = 0
    var isReady: Bool { lock.withLock { completed == groups.count } }
    private(set) var masks: [[UInt8]]

    init(_ fills: [QueuedOutlineFill], scratch: CpuBootFillScratch? = nil) {
        self.fills = fills
        let weighted = OutlineMaskFiller.shareRows(fills).map { indexes in
            let area = indexes.reduce(UInt64(0)) { sum, index in
                let r = fills[Int(index)].rect
                return sum + UInt64(r.z) * UInt64(r.w)
            }
            return (indexes, area)
        }
        self.groups = weighted.sorted { $0.1 > $1.1 }.map(\.0)
        self.texels = weighted.reduce(0) { $0 + $1.1 }
        self.scratch = scratch
        (masks, generation) = scratch?.take(fills.count) ?? (Array(repeating: [], count: fills.count), 0)
    }

    deinit {
        scratch?.put(&masks, groups: groups, generation: generation)
    }

    func work<L: OutlineCoverageLanes>(_ store: OutlineStore, using: L.Type) {
        var outputs = [[UInt8]]()
        while let group = lock.withLock({ () -> [UInt32]? in
            guard next < groups.count else { return nil }
            let group = groups[next]
            next += 1
            outputs.removeAll(keepingCapacity: true)
            outputs.reserveCapacity(group.count)
            for index in group {
                outputs.append(masks[Int(index)])
                masks[Int(index)] = []
            }
            return group
        }) {
            var census: OutlineFillCensus?
            OutlineMaskFiller.fillShared(L.self, store: store, fills: fills, group: group,
                                         outs: &outputs, census: &census)
            lock.withLock {
                for (offset, index) in group.enumerated() {
                    swap(&masks[Int(index)], &outputs[offset])
                }
                completed += 1
            }
        }
    }
}

extension CpuBootPool {
    func fillMasks(_ fills: [QueuedOutlineFill], store: OutlineStore) -> (masks: [[UInt8]], texels: UInt64) {
        fillMasks(fills, store: store, lanes: .native)
    }

    func fillMasks(
        _ fills: [QueuedOutlineFill], store: OutlineStore, lanes: OutlineFillLanes
    ) -> (masks: [[UInt8]], texels: UInt64) {
        let batch = runMaskJobs(fills, store: store, lanes: lanes, scratch: nil)
        return (batch.masks, batch.texels)
    }

    func fillRetainedMasks(_ fills: [QueuedOutlineFill], store: OutlineStore) -> CpuBootMaskBatch {
        runMaskJobs(fills, store: store, lanes: .native, scratch: rasterScratch.maskFill)
    }

    private func runMaskJobs(_ fills: [QueuedOutlineFill], store: OutlineStore, lanes: OutlineFillLanes,
                             scratch: CpuBootFillScratch?) -> CpuBootMaskBatch {
        let batch = CpuBootMaskBatch(fills, scratch: scratch)
        let count = min(threads, batch.requestedThreads)
        let extra = max(0, count - 1)
        switch lanes {
        case .native:
            run(extra: extra) { batch.work(store, using: OutlineF8.self) }
        case .portable:
            run(extra: extra) { batch.work(store, using: OutlineF4.self) }
        case .one:
            run(extra: extra) { batch.work(store, using: Float.self) }
        }
        return batch
    }
}

extension CpuBoot {
    /// Work completed by a single drain of the atlas's pending outline masks.
    public struct FillReport: Sendable, Equatable {
        public var threads: Int
        public var masks: Int
        public var texels: UInt64
        public var coverNs: UInt64
        public var copyNs: UInt64

        public init(threads: Int = 1, masks: Int = 0, texels: UInt64 = 0,
                    coverNs: UInt64 = 0, copyNs: UInt64 = 0) {
            self.threads = threads
            self.masks = masks
            self.texels = texels
            self.coverNs = coverNs
            self.copyNs = copyNs
        }
    }

    /// Materializes queued masks in their atlas pages before direct CPU sampling.
    /// Empty batches run inline. This leaves the atlas's renderer binding intact.
    @discardableResult
    public static func fillMasks(_ atlas: GlyphAtlas, threads: Int = 1) -> FillReport {
        atlas.materializePendingMasks(on: nil, threads: threads)
    }
}
