import Foundation
import Rune

public let exportFlagStageValid: UInt16 = 1 << 0
public let exportFlagHostValid: UInt16 = 1 << 1
public let exportFlagBreach: UInt16 = 1 << 2
public let exportFlagTriggerHit: UInt16 = 1 << 3
public let exportFlagHasAlloc: UInt16 = 1 << 4

func outcomeIndex(_ outcome: FrameOutcome) -> Int {
    switch outcome {
    case .drawn: 0
    case .unchanged: 1
    case .skipped: 2
    }
}

struct AttemptRecord {
    var seq: UInt64
    var epoch: Double
    var at: Double
    var outcome: FrameOutcome
    var work: Duration?
    var stages: StageTimes?
    var hostAttr: HostAttribution
    var inputToFrame: Duration?
    var uiAlloc: ThreadTraffic?
    var gpuStats: FrameGpuStats? = nil
    var breached: Bool
    var triggerHit: Bool
    var quietThresholdUs: UInt32

    var shouldRetain: Bool {
        guard outcome != .drawn && quietThresholdUs > 0 else { return true }
        if let stages, nanosToUsRound64(stages.workExclusiveNanos) >= quietThresholdUs { return true }
        if case .available(let host) = hostAttr, host.nonPacingMeasuredUs >= quietThresholdUs { return true }
        return false
    }
}

final class ExportRing {
    private(set) var capacity: Int
    private(set) var allocatedCapacity: Int
    private(set) var topSystems = [String]()
    private var head = 0
    private(set) var count = 0
    private(set) var outcomeCounts = [UInt64](repeating: 0, count: 3)
    private(set) var omittedQuietAttempts: UInt64 = 0
    private(set) var hostUnavailableCount: UInt64 = 0
    private var items: UnsafeMutablePointer<ExportFrame>
    private var allocation: UnsafeMutableRawPointer

    var retainedBytes: Int {
        MemoryLayout<ExportRing>.size + allocatedCapacity * MemoryLayout<ExportFrame>.stride
            + topSystems.capacity * MemoryLayout<String>.stride
    }

    private static func allocate(_ count: Int) -> (UnsafeMutableRawPointer, UnsafeMutablePointer<ExportFrame>)? {
        let stride = MemoryLayout<ExportFrame>.stride
        let mask = MemoryLayout<ExportFrame>.alignment - 1
        guard count <= (Int.max - mask) / stride, let raw = malloc(stride * count + mask) else { return nil }
        let offset = (0 &- Int(bitPattern: raw)) & mask
        return (raw, (raw + offset).bindMemory(to: ExportFrame.self, capacity: count))
    }

    /// Capacity is a user-provided retention limit, not a reservation.
    /// Allocate fallibly, starting with at most 64 slots.
    init?(capacity: Int) {
        let initial = min(capacity, 64)
        guard capacity > 0, let (raw, pointer) = Self.allocate(initial) else { return nil }
        allocation = raw
        items = pointer
        allocatedCapacity = initial
        self.capacity = capacity
    }

    private func grow() {
        // The initial storage and all partially grown buffers are contiguous.
        // Overwriting begins only once the ring reaches its effective limit.
        let target = min(capacity, allocatedCapacity * 2)
        guard let (raw, pointer) = Self.allocate(target) else {
            capacity = count
            return
        }
        pointer.moveInitialize(from: items, count: count)
        free(allocation)
        allocation = raw
        items = pointer
        allocatedCapacity = target
    }

    deinit {
        items.deinitialize(count: count)
        free(allocation)
    }

    @discardableResult
    func recordAttempt(_ record: AttemptRecord) -> ExportFrame? {
        let index = outcomeIndex(record.outcome)
        outcomeCounts[index] = outcomeCounts[index].addingClamped(1)
        guard record.shouldRetain else {
            omittedQuietAttempts = omittedQuietAttempts.addingClamped(1)
            return nil
        }
        var frame = ExportFrame(seq: record.seq, atUs: nanosToUsRound64(elapsedNanos(record.epoch, record.at)),
                                outcome: record.outcome)
        if record.breached { frame.flags |= exportFlagBreach }
        if record.triggerHit { frame.flags |= exportFlagTriggerHit }
        if let allocation = record.uiAlloc {
            frame.flags |= exportFlagHasAlloc
            frame.uiAllocBytes = allocation.bytes
            if allocation.requests > UInt32.max { frame.flags |= exportFlagSaturated }
            frame.uiAllocCount = UInt32(clamping: allocation.requests)
        }
        if let stages = record.stages {
            frame.flags |= exportFlagStageValid
            for i in 0..<exportStageCount {
                let nanos = stages[nanos: i]
                if nanos == UInt32.max { frame.flags |= exportFlagSaturated }
                frame.setStageUs(nanosToUsRound(nanos), at: i)
            }
            frame.pacingUs = nanosToUsRound(stages.pacingCalls.monitorNanoseconds)
        }
        switch record.hostAttr {
        case .available(let host):
            frame.flags |= exportFlagHostValid
            frame.hostSpans = host.entries
            frame.omittedHostUs = host.omittedUs
            frame.pollCount = host.pollCount
            frame.setTopSystem(host.topSystem, in: &topSystems)
            if frame.topSystemIdx > 0 { frame.topSystemUs = host.topSystemUs }
            if let stages = record.stages {
                let runtime = stages[nanos: stageIndex(.runtime)]
                frame.runtimeUninstrumentedUs = nanosToUsRound(runtime.subtractingClamped(host.runtimeAttributedNs))
            }
        case .unavailable:
            hostUnavailableCount = hostUnavailableCount.addingClamped(1)
        }
        if record.outcome == .drawn, let work = record.work {
            frame.workUs = nanosToUsRound(work.monitorNanoseconds)
        }
        frame.inputToFrameUs = record.inputToFrame.map { nanosToUsRound($0.monitorNanoseconds) }
        if let stats = record.gpuStats { frame.setGpuStats(stats) }
        if count == allocatedCapacity && count < capacity { grow() }
        if count < capacity {
            items.advanced(by: count).initialize(to: frame)
            count += 1
        } else {
            items[head] = frame
            head = (head + 1) % capacity
        }
        return frame
    }

    /// Timestamp queries normally retire a few draws behind presentation.
    /// Search backwards so a late result can only update a retained frame.
    @discardableResult
    func backfillGpuUs(seq: UInt64, gpuUs: UInt32) -> Bool {
        for offset in (0..<count).reversed() {
            let index = (head + offset) % count
            if items[index].seq == seq {
                items[index].setGpuUs(gpuUs)
                return true
            }
        }
        return false
    }

    func backfillStage(seq: UInt64?, stage: FrameStage, duration: Duration, work: Duration?,
                       breached: Bool, triggerHit: Bool) -> ExportFrame? {
        for offset in (0..<count).reversed() {
            let index = (head + offset) % count
            if seq == nil || seq == items[index].seq {
                items[index].addStage(stage, duration: duration, work: work, breached: breached, triggerHit: triggerHit)
                return items[index]
            }
        }
        return nil
    }

    func frames() -> [ExportFrame] {
        var output: [ExportFrame] = []
        output.reserveCapacity(count)
        output.append(contentsOf: UnsafeBufferPointer(start: items + head, count: count - head))
        if head > 0 { output.append(contentsOf: UnsafeBufferPointer(start: items, count: head)) }
        return output
    }

    func clear() {
        items.deinitialize(count: count)
        topSystems.removeAll(keepingCapacity: true)
        count = 0
        head = 0
        for i in 0..<3 { outcomeCounts[i] = 0 }
        omittedQuietAttempts = 0
        hostUnavailableCount = 0
    }
}

enum ExportRingState {
    case inactive
    /// Recording was enabled while hidden. Storage is materialized on
    /// visibility or the first sample, whichever comes first.
    case dormant(Int)
    case active(ExportRing)
    case preservedWhileFrozen(ExportRing)

    var readable: ExportRing? {
        switch self {
        case .inactive, .dormant: nil
        case .active(let ring), .preservedWhileFrozen(let ring): ring
        }
    }

    var activeRing: ExportRing? {
        if case .active(let ring) = self { return ring }
        return nil
    }

    mutating func materialize() -> ExportRing? {
        if case .dormant(let capacity) = self {
            self = ExportRing(capacity: capacity).map(Self.active) ?? .inactive
        }
        return activeRing
    }

    mutating func hideUnfrozen() {
        if let ring = activeRing, ring.count == 0 { self = .dormant(ring.capacity) }
    }

    mutating func setRecording(_ active: Bool, visible: Bool = true, frozen: Bool, capacity: Int) {
        if active {
            if let ring = readable {
                self = .active(ring)
            } else {
                self = capacity > 0 ? .dormant(capacity) : .inactive
                if visible { _ = materialize() }
            }
        } else if frozen, let ring = readable {
            self = .preservedWhileFrozen(ring)
        } else {
            self = .inactive
        }
    }

    mutating func unfreeze(visible: Bool = true) {
        if case .preservedWhileFrozen = self { self = .inactive }
        if visible { _ = materialize() }
        else { hideUnfrozen() }
    }

    mutating func clear(visible: Bool = true) {
        switch self {
        case .inactive, .dormant: break
        case .active(let ring):
            if visible { ring.clear() }
            else { self = .dormant(ring.capacity) }
        case .preservedWhileFrozen: self = .inactive
        }
    }
}
