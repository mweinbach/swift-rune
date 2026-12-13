import Foundation

/// Zero disables an individual byte cap. A zero frame or worker count disables admission.
public struct FrameBudget: Sendable, Equatable {
    public var maxFrames, maxInFlight: Int
    public var maxBytes, maxGPUBytes, maxCPUBytes: UInt64

    public static let hd1080p = Self(maxFrames: 16, maxBytes: 160 * 1024 * 1024)
    public static let uhd4K = Self(maxFrames: 8, maxBytes: 256 * 1024 * 1024, maxInFlight: 3)

    public init(maxFrames: Int = 12, maxBytes: UInt64 = 256 * 1024 * 1024,
                maxGPUBytes: UInt64 = 0, maxCPUBytes: UInt64 = 0, maxInFlight: Int = 4) {
        self.maxFrames = max(0, maxFrames)
        self.maxBytes = maxBytes
        self.maxGPUBytes = maxGPUBytes
        self.maxCPUBytes = maxCPUBytes
        self.maxInFlight = max(0, maxInFlight)
    }

    public func withMaxFrames(_ count: Int) -> Self {
        var budget = self
        budget.maxFrames = max(0, count)
        return budget
    }

    public func withMaxBytes(_ bytes: UInt64) -> Self {
        var budget = self
        budget.maxBytes = bytes
        return budget
    }

    public func withMaxCPUBytes(_ bytes: UInt64) -> Self {
        var budget = self
        budget.maxCPUBytes = bytes
        return budget
    }

    public func withMaxGPUBytes(_ bytes: UInt64) -> Self {
        var budget = self
        budget.maxGPUBytes = bytes
        return budget
    }

    public func withMaxInFlight(_ count: Int) -> Self {
        var budget = self
        budget.maxInFlight = max(0, count)
        return budget
    }

    fileprivate func allows(_ memory: FrameMemory) -> Bool {
        (maxBytes == 0 || memory.totalBytes <= maxBytes)
            && (maxGPUBytes == 0 || memory.gpuBytes <= maxGPUBytes)
            && (maxCPUBytes == 0 || memory.cpuBytes <= maxCPUBytes)
    }
}

public struct FrameCacheStats: Sendable, Equatable {
    public fileprivate(set) var residentFrames = 0
    public fileprivate(set) var residentMemory: FrameMemory = .zero
    public fileprivate(set) var inFlight = 0
    public fileprivate(set) var activeInFlight = 0
    public fileprivate(set) var reservedMemory: FrameMemory = .zero
    public fileprivate(set) var generation: UInt64 = 0
    public fileprivate(set) var hits: UInt64 = 0
    public fileprivate(set) var misses: UInt64 = 0
    public fileprivate(set) var evictions: UInt64 = 0
    public fileprivate(set) var cancellations: UInt64 = 0
    public fileprivate(set) var backpressureRejections: UInt64 = 0
    public fileprivate(set) var discardedStale: UInt64 = 0
}

public typealias CacheStats = FrameCacheStats
public typealias CancelToken = DecodeCancelToken

public enum BackpressureReason: Sendable {
    case inFlightFull, memoryBudgetFull, budgetDisabled
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public enum AcquireOutcome: Sendable {
    case admitted(DecodeTicket)
    case alreadyCached(VideoFrame)
    case alreadyInFlight
    case backpressured(BackpressureReason)
}

public enum InsertOutcome: Sendable, Equatable {
    case cached(evicted: Int)
    case rejectedOverBudget
}

public enum CompleteOutcome: Sendable, Equatable {
    case cached(evicted: Int)
    case discardedCancelled
    case rejectedOverBudget
}

/// A decoder may retain this cancellation signal independently of its reservation.
public final class DecodeCancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    public var isCancelled: Bool { lock.withLock { cancelled } }

    fileprivate func cancel() -> Bool {
        lock.withLock {
            guard !cancelled else { return false }
            cancelled = true
            return true
        }
    }
}

/// A decode reservation stays charged until completion or the last ticket reference drops.
/// Cancellation alone cannot free a slot while its worker may still hold resources.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public final class DecodeTicket: Sendable {
    fileprivate let owner: FrameRingCache
    fileprivate let id: UInt64
    public let key: FrameKey
    public let priority: DecodePriority
    public let generation: UInt64
    public let estimatedMemory: FrameMemory
    public let cancelToken: DecodeCancelToken
    public var isCancelled: Bool { cancelToken.isCancelled }
    public var reservedBytes: UInt64 { estimatedMemory.totalBytes }

    fileprivate init(owner: FrameRingCache, id: UInt64, job: FrameRingCache.Job, generation: UInt64) {
        self.owner = owner
        self.id = id
        self.generation = generation
        key = job.key
        priority = job.priority
        estimatedMemory = job.estimated
        cancelToken = job.token
    }

    deinit { owner.abandon(id) }
}

/// Bounded decoded-picture cache and worker admission for interactive scrubbing.
/// Evictions release references outside the lock so decoder callbacks may re-enter.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public final class FrameRingCache: @unchecked Sendable {
    fileprivate struct Job {
        let key: FrameKey
        let priority: DecodePriority
        let estimated: FrameMemory
        let token = DecodeCancelToken()
    }

    private struct Entry {
        let frame: VideoFrame
        var used: UInt64
    }

    private let lock = NSLock()
    private var limits: FrameBudget
    private var entries: [FrameKey: Entry] = [:]
    private var jobs: [UInt64: Job] = [:]
    private var focus: FrameKey?
    private var window: Set<FrameKey> = []
    private var sequence: UInt64 = 0
    private var counters = FrameCacheStats()

    public init(budget: FrameBudget = FrameBudget()) { limits = budget }

    public var budget: FrameBudget { lock.withLock { limits } }
    public var generation: UInt64 { lock.withLock { counters.generation } }

    public var stats: FrameCacheStats {
        lock.withLock {
            var result = counters
            result.residentFrames = entries.count
            result.inFlight = jobs.count
            result.activeInFlight = jobs.values.count { !$0.token.isCancelled }
            return result
        }
    }

    @discardableResult
    public func setBudget(_ budget: FrameBudget) -> Int {
        var retired: [VideoFrame] = []
        defer { withExtendedLifetime(retired) {} }
        return lock.withLock {
            limits = budget
            return trimLocked(incoming: nil, retired: &retired)
        }
    }

    public func get(_ key: FrameKey) -> VideoFrame? {
        lock.withLock {
            if let frame = hitLocked(key) { return frame }
            counters.misses.addToFrameCount(1)
            return nil
        }
    }

    public func peek(_ key: FrameKey) -> VideoFrame? { lock.withLock { entries[key]?.frame } }
    public func contains(_ key: FrameKey) -> Bool { peek(key) != nil }

    @discardableResult
    public func insert(_ key: FrameKey, frame: VideoFrame) -> InsertOutcome {
        var retired: [VideoFrame] = []
        defer { withExtendedLifetime(retired) {} }
        return lock.withLock { insertLocked(key, frame: frame, retired: &retired) }
    }

    public func remove(_ key: FrameKey) -> VideoFrame? { lock.withLock { removeLocked(key) } }

    @discardableResult
    public func evictStream(_ streamId: UInt64) -> Int {
        var retired: [VideoFrame] = []
        defer { withExtendedLifetime(retired) {} }
        return lock.withLock {
            let keys = entries.keys.filter { $0.streamId == streamId }
            for key in keys {
                if let frame = removeLocked(key) { retired.append(frame) }
            }
            counters.evictions.addToFrameCount(UInt64(retired.count))
            cancelLocked { $0.streamId == streamId }
            return retired.count
        }
    }

    @discardableResult
    public func clear() -> Int {
        let retired = lock.withLock {
            let previous = entries
            entries = [:]
            counters.residentMemory = .zero
            cancelLocked { _ in true }
            return previous
        }
        return retired.count
    }

    @discardableResult
    public func setScrubFocus(playhead: FrameKey?, desiredWindow: [FrameKey]) -> Int {
        lock.withLock { focusLocked(playhead, desired: desiredWindow) }
    }

    public func planWarmup(playhead: FrameIndex, direction: ScrubDirection, clips: [MediaTimelineClip],
                           window: NeighborWindow = NeighborWindow()) -> WarmupPlan {
        var plan = WarmupPlan(playhead: playhead, direction: direction, clips: clips, window: window)
        let desired = plan.desiredFrames.map(\.key)
        lock.withLock {
            plan.cancelledTickets = focusLocked(plan.playhead?.key, desired: desired)
            let active = Set(jobs.values.compactMap { $0.token.isCancelled ? nil : $0.key })
            plan.missingFrames = plan.desiredFrames.filter { entries[$0.key] == nil && !active.contains($0.key) }
            var streams = Set(entries.keys.map(\.streamId))
            streams.formUnion(jobs.values.map(\.key.streamId))
            plan.coldStreams = streams.subtracting(plan.warmStreams).sorted()
        }
        return plan
    }

    public func acquireDecode(_ key: FrameKey, priority: DecodePriority, estimated: FrameMemory) -> AcquireOutcome {
        lock.withLock {
            if let frame = hitLocked(key) { return .alreadyCached(frame) }
            if jobs.values.contains(where: { $0.key == key && !$0.token.isCancelled }) { return .alreadyInFlight }
            guard limits.maxFrames > 0, limits.maxInFlight > 0 else { return rejectLocked(.budgetDisabled) }
            guard limits.allows(estimated) else { return rejectLocked(.memoryBudgetFull) }
            let full = jobs.count >= limits.maxInFlight
            let reserved = counters.reservedMemory.saturatingAdd(estimated)
            if full || !limits.allows(reserved) {
                if priority == .playhead { preemptLocked() }
                return rejectLocked(full ? .inFlightFull : .memoryBudgetFull)
            }
            sequence &+= 1
            let job = Job(key: key, priority: priority, estimated: estimated)
            jobs[sequence] = job
            counters.reservedMemory = reserved
            return .admitted(DecodeTicket(owner: self, id: sequence, job: job, generation: counters.generation))
        }
    }

    @discardableResult
    public func completeDecode(_ ticket: DecodeTicket, frame: VideoFrame) -> CompleteOutcome {
        var retired: [VideoFrame] = []
        defer { withExtendedLifetime((ticket, retired)) {} }
        return lock.withLock {
            guard ticket.owner === self, let job = releaseLocked(ticket.id), !job.token.isCancelled else {
                counters.discardedStale.addToFrameCount(1)
                return .discardedCancelled
            }
            switch insertLocked(job.key, frame: frame, retired: &retired) {
            case .cached(let evicted): return .cached(evicted: evicted)
            case .rejectedOverBudget: return .rejectedOverBudget
            }
        }
    }

    @discardableResult
    public func cancelKey(_ key: FrameKey) -> Int { lock.withLock { cancelLocked { $0 == key } } }

    @discardableResult
    public func cancelAllInFlight() -> Int { lock.withLock { cancelLocked { _ in true } } }

    fileprivate func abandon(_ id: UInt64) { lock.withLock { _ = releaseLocked(id) } }

    private func hitLocked(_ key: FrameKey) -> VideoFrame? {
        guard let frame = entries[key]?.frame else { return nil }
        sequence &+= 1
        entries[key]?.used = sequence
        counters.hits.addToFrameCount(1)
        return frame
    }

    private func removeLocked(_ key: FrameKey) -> VideoFrame? {
        guard let frame = entries.removeValue(forKey: key)?.frame else { return nil }
        counters.residentMemory = counters.residentMemory.saturatingSub(frame.memory)
        return frame
    }

    private func insertLocked(_ key: FrameKey, frame: VideoFrame, retired: inout [VideoFrame]) -> InsertOutcome {
        guard limits.maxFrames > 0, limits.allows(frame.memory) else { return .rejectedOverBudget }
        if let old = removeLocked(key) { retired.append(old) }
        let evicted = trimLocked(incoming: frame.memory, retired: &retired)
        sequence &+= 1
        entries[key] = Entry(frame: frame, used: sequence)
        counters.residentMemory = counters.residentMemory.saturatingAdd(frame.memory)
        return .cached(evicted: evicted)
    }

    private func trimLocked(incoming: FrameMemory?, retired: inout [VideoFrame]) -> Int {
        func rank(_ key: FrameKey) -> Int {
            key == focus ? 2 : (window.contains(key) ? 1 : 0)
        }
        let prior = retired.count
        while entries.count + (incoming == nil ? 0 : 1) > limits.maxFrames
                || !limits.allows(counters.residentMemory.saturatingAdd(incoming ?? .zero)) {
            let victim = entries.min {
                (rank($0.key), $0.value.used, $0.key) < (rank($1.key), $1.value.used, $1.key)
            }
            guard let victim, let old = removeLocked(victim.key) else { break }
            retired.append(old)
        }
        let count = retired.count - prior
        counters.evictions.addToFrameCount(UInt64(count))
        return count
    }

    private func releaseLocked(_ id: UInt64) -> Job? {
        guard let job = jobs.removeValue(forKey: id) else { return nil }
        counters.reservedMemory = counters.reservedMemory.saturatingSub(job.estimated)
        return job
    }

    private func focusLocked(_ playhead: FrameKey?, desired: [FrameKey]) -> Int {
        counters.generation.addToFrameCount(1)
        focus = playhead
        window = Set(desired)
        if let playhead { window.insert(playhead) }
        return cancelLocked { !window.contains($0) }
    }

    @discardableResult
    private func cancelLocked(where matches: (FrameKey) -> Bool) -> Int {
        var count = 0
        for job in jobs.values where matches(job.key) && job.token.cancel() { count += 1 }
        counters.cancellations.addToFrameCount(UInt64(count))
        return count
    }

    private func rejectLocked(_ reason: BackpressureReason) -> AcquireOutcome {
        counters.backpressureRejections.addToFrameCount(1)
        return .backpressured(reason)
    }

    private func preemptLocked() {
        let candidate = jobs.lazy.filter { $0.value.priority != .playhead && !$0.value.token.isCancelled }
            .min { ($0.value.priority.rawValue, $0.key) < ($1.value.priority.rawValue, $1.key) }
        if let candidate, candidate.value.token.cancel() { counters.cancellations.addToFrameCount(1) }
    }
}

private extension UInt64 {
    mutating func addToFrameCount(_ amount: UInt64) {
        self += Swift.min(amount, .max - self)
    }
}
