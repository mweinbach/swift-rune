import Rune
import let RunePerf.latencyWindow

/// The live plot, breach sample and statistical windows have independent
/// capacities. Ordered access follows the oldest through newest sample.
struct MonitorRing<Element>: RandomAccessCollection {
    typealias Index = Int
    private var items: [Element] = []
    private var head = 0
    let capacity: Int

    init(capacity: Int) { self.capacity = Swift.max(capacity, 0) }

    var startIndex: Int { 0 }
    var endIndex: Int { items.count }

    subscript(index: Int) -> Element {
        precondition(indices.contains(index))
        let i = head + index
        return items[i < items.count ? i : i - items.count]
    }

    var retainedBytes: Int { items.capacity * MemoryLayout<Element>.stride }

    mutating func reserveFull() { items.reserveCapacity(capacity) }

    func orderedSnapshot() -> [Element] {
        var result = [Element]()
        result.reserveCapacity(items.count)
        result.append(contentsOf: items[head...])
        result.append(contentsOf: items[..<head])
        return result
    }

    func copyInto(_ destination: inout Self) {
        precondition(capacity == destination.capacity)
        // Reuse the receiving buffer, including after wrapping. Sharing the
        // producer's COW storage here would allocate on its next frame.
        destination.items.removeAll(keepingCapacity: true)
        destination.items.append(contentsOf: items)
        destination.head = head
    }

    mutating func replaceNewest(_ item: Element) {
        precondition(!items.isEmpty)
        items[head == 0 ? items.count - 1 : head - 1] = item
    }

    @discardableResult
    mutating func push(_ item: Element) -> Element? {
        guard capacity > 0 else { return nil }
        if items.count < capacity {
            if items.count == items.capacity {
                let target = Swift.min(capacity, Swift.max(16, items.count * 2))
                items.reserveCapacity(target)
            }
            items.append(item)
            return nil
        }
        let retired = items[head]
        items[head] = item
        head = (head + 1) % capacity
        return retired
    }

    mutating func clear() {
        items.removeAll(keepingCapacity: true)
        head = 0
    }
}

extension MonitorRing: Sendable where Element: Sendable {}

/// Memoization and paint cache observations from the latest measured draws.
public struct FrameCacheSummary: Sendable, Equatable {
    public var memo: CacheCounts
    public var paint: CacheCounts

    public init(memo: CacheCounts = .init(), paint: CacheCounts = .init()) {
        self.memo = memo
        self.paint = paint
    }
}

struct StatsWindow {
    // A stage contributes at most UInt32.max nanoseconds. A thousand
    // such observations fit in UInt64, including across a rolling eviction.
    private struct StageSums {
        private var first = SIMD16<UInt64>.zero
        private var last = SIMD4<UInt64>.zero
        private var fallback: UInt64 = 0
        subscript(_ i: Int) -> UInt64 {
            get { i < 16 ? first[i] : i < 20 ? last[i - 16] : fallback }
            set {
                if i < 16 { first[i] = newValue }
                else if i < 20 { last[i - 16] = newValue }
                else { fallback = newValue }
            }
        }
    }

    struct Slot {
        fileprivate var times: StageTimes
        // Keep a statistics slot within 112 bytes, matching the compact
        // export counter. FrameSample.uiAlloc retains the full traffic.
        private let allocations: UInt32
        private let cacheCounts: FrameCacheCounts
        private let inputNs: UInt32
        fileprivate var flags: UInt8

        init(stages: StageTimes?, cache: FrameCacheCounts?, inputToFrame: Duration?,
             uiAllocBytes: UInt64?, breached: Bool) {
            times = stages ?? .init()
            allocations = UInt32(clamping: uiAllocBytes ?? 0)
            cacheCounts = cache ?? .init()
            inputNs = inputToFrame.map { min(UInt32.max - 1, UInt32(clamping: $0.monitorNanoseconds)) } ?? .max
            flags = (breached ? 1 : 0) | (stages != nil ? 2 : 0)
                | (cache != nil ? 4 : 0) | (uiAllocBytes != nil ? 8 : 0)
        }

        var breached: Bool { flags & 1 != 0 }
        var stages: StageTimes? { flags & 2 != 0 ? times : nil }
        var cache: FrameCacheCounts? { flags & 4 != 0 ? cacheCounts : nil }
        var uiAllocBytes: UInt64? { flags & 8 != 0 ? UInt64(allocations) : nil }
        var inputToFrame: Duration? { inputNs == .max ? nil : .nanoseconds(inputNs) }
    }

    private var slots = MonitorRing<Slot>(capacity: latencyWindow)
    private var sums = StageSums()
    private var breaches = StageSums()
    private var allocSum = MonitorSum()
    private var allocCount = 0

    private(set) var eligibleCount = 0
    private(set) var cacheSummary = FrameCacheSummary()

    var retainedBytes: Int {
        slots.retainedBytes
    }

    mutating func reserveFull() { slots.reserveFull() }

    mutating func push(stages: StageTimes?, cache: FrameCacheCounts?, inputToFrame: Duration?,
                       uiAllocBytes: UInt64?, breached: Bool) {
        let slot = Slot(stages: stages, cache: cache, inputToFrame: inputToFrame,
                        uiAllocBytes: uiAllocBytes, breached: breached)
        if let previous = slots.push(slot) { update(previous, adding: false) }
        update(slot, adding: true)
    }

    /// A11y delivery can arrive after the last draw. Update its exclusive
    /// stage and promote the whole sample if it just crossed the budget.
    mutating func addLatestStage(_ stage: FrameStage, duration: Duration, nowBreached: Bool) {
        guard var slot = slots.last else { return }
        let index = stageIndex(stage)
        if slot.stages == nil {
            slot.flags |= 2
            eligibleCount += 1
        }
        let old = slot.times[nanos: index]
        slot.times.addStage(stage, duration: duration)
        let delta = slot.times[nanos: index] - old
        sums[index] += delta
        if slot.breached {
            breaches[index] += delta
        } else if nowBreached {
            slot.flags |= 1
            for i in 0..<exportStageCount { breaches[i] += slot.times[nanos: i] }
        }
        slots.replaceNewest(slot)
    }

    private mutating func update(_ slot: Slot, adding: Bool) {
        if let counts = slot.cache {
            let memo = CacheCounts(hits: UInt64(counts.memoHits), misses: UInt64(counts.memoMisses))
            let paint = CacheCounts(hits: UInt64(counts.paintHits), misses: UInt64(counts.paintMisses))
            if adding {
                cacheSummary.memo = cacheSummary.memo.saturatingAdd(memo)
                cacheSummary.paint = cacheSummary.paint.saturatingAdd(paint)
            } else {
                cacheSummary.memo = cacheSummary.memo.saturatingSub(memo)
                cacheSummary.paint = cacheSummary.paint.saturatingSub(paint)
            }
        }
        if let bytes = slot.uiAllocBytes {
            if adding { allocSum.add(bytes) } else { allocSum.subtract(bytes) }
            allocCount += adding ? 1 : -1
        }
        guard let stages = slot.stages else { return }
        eligibleCount += adding ? 1 : -1
        for i in 0..<exportStageCount {
            let nanos = stages[nanos: i]
            if adding {
                sums[i] += nanos
                if slot.breached { breaches[i] += nanos }
            } else {
                sums[i] -= nanos
                if slot.breached { breaches[i] -= nanos }
            }
        }
    }

    var meanAllocBytes: Double? {
        allocCount > 0 ? allocSum.asDouble / Double(allocCount) : nil
    }

    var inputToFrameP95: Duration? {
        let values = slots.compactMap(\.inputToFrame).sorted()
        guard !values.isEmpty else { return nil }
        return values[Quantile.p95.rank(values.count) - 1]
    }

    var meanStages: StageTimes? {
        guard eligibleCount > 0 else { return nil }
        var result = StageTimes()
        for i in 0..<exportStageCount {
            result[nanos: i] = sums[i] / UInt64(eligibleCount)
        }
        return result
    }

    var dominantBreachStage: FrameStage? {
        var best: FrameStage?
        var cost: UInt64 = 0
        for (i, stage) in monitorStages.enumerated() where isNonPacingStage(stage) && breaches[i] > cost {
            best = stage
            cost = breaches[i]
        }
        return best
    }

    mutating func clear() {
        slots.clear()
        for i in 0..<exportStageCount {
            sums[i] = .init()
            breaches[i] = .init()
        }
        allocSum = .init()
        allocCount = 0
        eligibleCount = 0
        cacheSummary = .init()
    }
}
