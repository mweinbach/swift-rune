import Foundation

/// Four queries keep frame timing asynchronous even with three drawables in flight.
public let GPU_TIMER_SLOTS = 4

/// A callback harvest never asks a driver to advance outstanding work.
public enum TimerPollMode: Sendable, Equatable {
    case harvestSignalsOnly
    case pollDevice
}

public enum SlotPhase: Sendable, Hashable {
    case idle
    case recorded(frameSeq: UInt64)
    case awaitingGpu(frameSeq: UInt64)
    case mapping(frameSeq: UInt64)

    public init() { self = .idle }
}

public enum SlotEvent: Sendable, Hashable {
    case encode(frameSeq: UInt64)
    case abortEncode
    case submitted(deferResolve: Bool)
    case gpuWorkDone
    case mapReady
    case mapFailed
    case reset
}

public enum SlotEffect: Sendable, Hashable {
    case requestMap
    case awaitGpuDone
    case resolveAndMap
    case readAndUnmap(frameSeq: UInt64)
    case recoverStaging
}

/// Each recorded query owns its sequence until its own completion or an explicit reset.
/// Unrelated or duplicate notifications have no effect.
@discardableResult
public func stepSlot(_ phase: inout SlotPhase, _ event: SlotEvent) -> SlotEffect? {
    switch (phase, event) {
    case (.idle, .encode(let seq)):
        phase = .recorded(frameSeq: seq)
    case (.recorded, .abortEncode):
        phase = .idle
    case (.recorded(let seq), .submitted(let deferred)):
        phase = deferred ? .awaitingGpu(frameSeq: seq) : .mapping(frameSeq: seq)
        return deferred ? .awaitGpuDone : .requestMap
    case (.awaitingGpu(let seq), .gpuWorkDone):
        phase = .mapping(frameSeq: seq)
        return .resolveAndMap
    case (.mapping(let seq), .mapReady):
        phase = .idle
        return .readAndUnmap(frameSeq: seq)
    case (.mapping, .mapFailed), (.mapping, .reset):
        phase = .idle
        return .recoverStaging
    case (_, .reset):
        phase = .idle
    default:
        break
    }
    return nil
}

public func ticksToGpuUs(_ begin: UInt64, _ end: UInt64, _ periodNs: Float) -> UInt32? {
    guard periodNs.isFinite, periodNs > 0, end >= begin, end != 0 else { return nil }
    return gpuMicroseconds(Double(end - begin) * Double(periodNs) / 1_000)
}

func gpuMicroseconds(_ microseconds: Double) -> UInt32? {
    guard microseconds.isFinite, microseconds >= 0 else { return nil }
    return UInt32(min(microseconds + 0.5, Double(UInt32.max)))
}

public struct GpuTimestampSample: Hashable, Sendable {
    public var frameSeq: UInt64
    public var gpuUs: UInt32

    public init(frameSeq: UInt64, gpuUs: UInt32) {
        self.frameSeq = frameSeq
        self.gpuUs = gpuUs
    }
}

/// A bounded, allocation-free batch of completed timing samples.
public struct CompletedTimestamps: RandomAccessCollection, Sendable, Equatable {
    private var items: (GpuTimestampSample?, GpuTimestampSample?, GpuTimestampSample?, GpuTimestampSample?) = (nil, nil, nil, nil)
    public var startIndex: Int { 0 }
    public private(set) var endIndex = 0

    public init() {}
    public var len: Int { endIndex }
    public func iter() -> Self { self }
    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.elementsEqual(rhs) }

    public subscript(index: Int) -> GpuTimestampSample {
        precondition(indices.contains(index))
        switch index {
        case 0: return items.0!
        case 1: return items.1!
        case 2: return items.2!
        default: return items.3!
        }
    }

    mutating func push(_ sample: GpuTimestampSample) {
        switch endIndex {
        case 0: items.0 = sample
        case 1: items.1 = sample
        case 2: items.2 = sample
        case 3: items.3 = sample
        default: return
        }
        endIndex += 1
    }
}

/// The owner records and submits a frame on its render thread. Device completion
/// callbacks deposit their result by ticket, without touching a live renderer.
/// No callback can steal a reused slot from a different generation.
public final class GpuTimestampRing: @unchecked Sendable {
    struct Ticket: Equatable, Sendable {
        let index: Int
        let generation: UInt64
    }

    private struct Slot {
        var generation: UInt64 = 0
        var phase = SlotPhase.idle
        var result: UInt32?
        var complete = false
    }

    private let lock = NSLock()
    private var slots = Array(repeating: Slot(), count: GPU_TIMER_SLOTS)
    private var nextSlot = 0
    private var active: Ticket?
    /// A native query can resolve before the window swap succeeds. Do
    /// not hand such a result to an observer until the host confirms it.
    private var awaitingWindow: Ticket?

    init() {}

    public var hasIdleSlot: Bool { lock.withLock { slots.contains { $0.phase == .idle } } }

    var hasInFlightWork: Bool {
        lock.withLock {
            slots.contains {
                switch $0.phase {
                case .awaitingGpu, .mapping: true
                case .idle, .recorded: false
                }
            }
        }
    }

    func holdForWindowSubmit() {
        lock.withLock { awaitingWindow = active }
    }

    func finishWindowSubmit() {
        lock.withLock {
            if let ticket = awaitingWindow, ticket == active {
                // The draw produced no timestamp pair.
                stepSlot(&slots[ticket.index].phase, .abortEncode)
                active = nil
            }
            awaitingWindow = nil
        }
    }

    private func discardWindowLocked() {
        guard let ticket = awaitingWindow else { return }
        awaitingWindow = nil
        guard slots[ticket.index].generation == ticket.generation else { return }
        stepSlot(&slots[ticket.index].phase, .reset)
        slots[ticket.index].result = nil
        slots[ticket.index].complete = false
        if active == ticket { active = nil }
    }

    @discardableResult
    func armFrame(_ frameSeq: UInt64) -> Ticket? {
        lock.withLock {
            discardWindowLocked()
            if let active {
                stepSlot(&slots[active.index].phase, .abortEncode)
                self.active = nil
            }
            for offset in 0..<GPU_TIMER_SLOTS {
                let i = (nextSlot + offset) % GPU_TIMER_SLOTS
                guard slots[i].phase == .idle else { continue }
                let generation = slots[i].generation &+ 1
                slots[i] = Slot(generation: generation == 0 ? 1 : generation)
                stepSlot(&slots[i].phase, .encode(frameSeq: frameSeq))
                let ticket = Ticket(index: i, generation: slots[i].generation)
                active = ticket
                nextSlot = (i + 1) % GPU_TIMER_SLOTS
                return ticket
            }
            return nil
        }
    }

    @discardableResult
    func onSubmitted(deferResolve: Bool) -> Ticket? {
        lock.withLock {
            guard let ticket = active else { return nil }
            stepSlot(&slots[ticket.index].phase, .submitted(deferResolve: deferResolve))
            active = nil
            return ticket
        }
    }

    func abortActive() {
        lock.withLock {
            discardWindowLocked()
            if let active { stepSlot(&slots[active.index].phase, .abortEncode) }
            active = nil
        }
    }

    func complete(_ ticket: Ticket, gpuUs: UInt32?) {
        lock.withLock {
            let i = ticket.index
            guard slots[i].generation == ticket.generation, !slots[i].complete else { return }
            switch slots[i].phase {
            case .idle, .recorded: return
            case .awaitingGpu: stepSlot(&slots[i].phase, .gpuWorkDone)
            case .mapping: break
            }
            slots[i].result = gpuUs
            slots[i].complete = true
        }
    }

    func pollCompleted(deviceLost: Bool = false) -> CompletedTimestamps {
        lock.withLock {
            var out = CompletedTimestamps()
            for i in slots.indices {
                if deviceLost {
                    stepSlot(&slots[i].phase, .reset)
                    slots[i].complete = false
                    continue
                }
                guard slots[i].complete, awaitingWindow?.index != i else { continue }
                slots[i].complete = false
                guard let gpuUs = slots[i].result else {
                    stepSlot(&slots[i].phase, .mapFailed)
                    continue
                }
                if case .readAndUnmap(let seq) = stepSlot(&slots[i].phase, .mapReady) {
                    out.push(GpuTimestampSample(frameSeq: seq, gpuUs: gpuUs))
                }
            }
            if deviceLost { active = nil; awaitingWindow = nil }
            return out
        }
    }
}

public struct FrameDrawStats: Equatable, Hashable, Sendable {
    public var drawCalls: UInt16
    public var renderPasses: UInt8

    public init(drawCalls: UInt16 = 0, renderPasses: UInt8 = 0) {
        self.drawCalls = drawCalls
        self.renderPasses = renderPasses
    }
}

/// Per-renderer draw statistics, owned by the command-encoding thread.
public final class FrameDrawCounters {
    private var stats = FrameDrawStats()
    private(set) var timestampsWritten = false

    init() {}

    func reset() {
        stats = FrameDrawStats()
        timestampsWritten = false
    }

    func addDraws(_ count: UInt32 = 1) {
        stats.drawCalls = UInt16(clamping: UInt64(stats.drawCalls) + UInt64(count))
    }

    func addPasses(_ count: UInt32 = 1) {
        stats.renderPasses = UInt8(clamping: UInt64(stats.renderPasses) + UInt64(count))
    }

    func addPass() { addPasses(1) }
    func markTimestampsWritten() { timestampsWritten = true }
    func clearTimestampsWritten() { timestampsWritten = false }

    func takeTimestampsWritten() -> Bool {
        defer { timestampsWritten = false }
        return timestampsWritten
    }

    func take() -> FrameDrawStats {
        defer { stats = FrameDrawStats() }
        return stats
    }
}
