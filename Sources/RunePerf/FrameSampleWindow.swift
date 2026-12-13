/// FIFO storage retained and reused at the frame recorder's high-water mark.
/// Indices are chronological offsets into the live part of the ring.
struct FrameSampleWindow: RandomAccessCollection, Sendable {
    typealias Index = Int
    private var slots: [FrameSample] = []
    private var head = 0
    private var ordered = true
    private let capacity: Int
    private(set) var count = 0

    init(capacity: Int, preallocate: Bool = false) {
        self.capacity = Swift.max(1, capacity)
        if preallocate { slots.reserveCapacity(self.capacity) }
    }

    var startIndex: Int { 0 }
    var endIndex: Int { count }

    private func slot(_ offset: Int) -> Int {
        let index = head + offset
        return index < capacity ? index : index - capacity
    }

    subscript(_ offset: Int) -> FrameSample {
        precondition(indices.contains(offset))
        return slots[slot(offset)]
    }

    mutating func append(_ sample: FrameSample) {
        if count == capacity { popFront() }
        if let last, last.timestampMs > sample.timestampMs { ordered = false }
        let index = slot(count)
        if index == slots.count {
            slots.append(sample)
        } else {
            slots[index] = sample
        }
        count += 1
    }

    private mutating func popFront() {
        head = slot(1)
        count -= 1
        if count <= 1 { ordered = true }
    }

    mutating func takeFront() -> FrameSample {
        let sample = self[0]
        popFront()
        return sample
    }

    mutating func prune(before cutoff: UInt64) {
        while let first, first.timestampMs < cutoff { popFront() }
        guard !ordered && cutoff > 0 else { return }
        // Applications may supply frame timestamps directly, including late
        // arrivals. Keep their original order and remove expired interior rows.
        var kept = 0
        var newest: UInt64 = 0
        ordered = true
        for i in indices {
            let sample = self[i]
            if sample.timestampMs < cutoff { continue }
            if sample.timestampMs < newest { ordered = false }
            newest = sample.timestampMs
            if kept != i { slots[slot(kept)] = sample }
            kept += 1
        }
        count = kept
    }

    var latestAnomalies: [FrameSample] {
        var result: [FrameSample] = []
        for sample in reversed() where sample.isAnomaly {
            result.append(sample)
            if result.count == 20 { break }
        }
        return result
    }

    struct Metrics {
        var work: PercentileStats?
        var allocations: PercentileStats?
        var inputLatency: PercentileStats?
        var gpu: PercentileStats?
    }

    func metrics() -> Metrics {
        var scratch: [Double] = []
        scratch.reserveCapacity(count)
        func metric(_ read: (FrameSample) -> Double?) -> PercentileStats? {
            scratch.removeAll(keepingCapacity: true)
            for sample in self {
                if let value = read(sample) { scratch.append(value) }
            }
            return PercentileStats.computeInPlace(&scratch)
        }
        return Metrics(work: metric { $0.workMs },
                       allocations: metric { $0.allocatedBytes.map { Double($0) } },
                       inputLatency: metric { $0.inputToFrameMs },
                       gpu: metric { $0.gpuMs })
    }
}
