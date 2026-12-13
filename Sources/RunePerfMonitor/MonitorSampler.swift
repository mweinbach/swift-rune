import Foundation

/// Sampling has two independent lifetimes. A lease generation owns the
/// published sample, while a worker generation protects a replacement
/// thread from a late cleanup belonging to its predecessor.
struct SamplingWorkerState {
    enum Phase: Equatable { case stopped, idle, requested, reading(queued: Bool) }
    enum Effect: Equatable { case none, wake, spawn(UInt64) }

    private(set) var subscribers = 0
    private(set) var generation: UInt64 = 0
    private(set) var workerGeneration: UInt64 = 0
    private(set) var phase = Phase.stopped
    private(set) var latest: MemorySample?

    mutating func subscribe() { subscribers += 1 }

    mutating func unsubscribe() {
        guard subscribers > 0 else { return }
        subscribers -= 1
        if subscribers == 0 {
            generation &+= 1
            latest = nil
            if phase == .requested { phase = .idle }
        }
    }

    mutating func request() -> Effect {
        guard subscribers > 0 else { return .none }
        switch phase {
        case .stopped:
            workerGeneration &+= 1
            phase = .requested
            return .spawn(workerGeneration)
        case .idle:
            phase = .requested
            return .wake
        case .requested:
            return .none
        case .reading:
            phase = .reading(queued: true)
            return .none
        }
    }

    mutating func beginRead() -> UInt64? {
        guard subscribers > 0 else {
            phase = .stopped
            return nil
        }
        guard phase == .requested else { return nil }
        phase = .reading(queued: false)
        return generation
    }

    mutating func completeRead(_ readGeneration: UInt64, sample: MemorySample) -> Bool {
        guard subscribers > 0 else {
            phase = .stopped
            return false
        }
        if generation == readGeneration { latest = sample }
        phase = phase == .reading(queued: true) ? .requested : .idle
        return true
    }

    mutating func workerExited(_ generation: UInt64) {
        if generation == workerGeneration { phase = .stopped }
    }
}

/// On-demand process sampler. One worker services all subscribed windows.
/// No polling timer or OS sampling is active until a lease requests a read.
public final class ProcessSampler: @unchecked Sendable {
    #if os(WASI)
    private let wake = NSLock()
    #else
    private let wake = NSCondition()
    #endif
    private var state = SamplingWorkerState()
    private let read: @Sendable () -> MemorySample

    public convenience init() { self.init(read: MemorySample.read) }
    init(read: @escaping @Sendable () -> MemorySample) { self.read = read }

    public var activeLeases: Int {
        wake.lock()
        defer { wake.unlock() }
        return state.subscribers
    }

    public var latest: MemorySample? {
        wake.lock()
        defer { wake.unlock() }
        return state.latest
    }

    public func subscribe() -> SamplingLease {
        wake.lock()
        state.subscribe()
        wake.unlock()
        return SamplingLease(self)
    }

    fileprivate func unsubscribe() {
        wake.lock()
        state.unsubscribe()
        #if !os(WASI)
        if state.subscribers == 0 { wake.broadcast() }
        #endif
        wake.unlock()
    }

    fileprivate func request() {
        #if !os(WASI)
        wake.lock()
        let effect = state.request()
        if effect == .wake { wake.signal() }
        wake.unlock()
        if case .spawn(let generation) = effect {
            let thread = Thread { [self] in run(generation) }
            thread.name = "rune-perf-memory"
            thread.start()
        }
        #endif
    }

    #if !os(WASI)
    private func run(_ workerGeneration: UInt64) {
        defer {
            wake.lock()
            state.workerExited(workerGeneration)
            wake.unlock()
        }
        while true {
            wake.lock()
            while state.subscribers > 0 && state.phase != .requested {
                wake.wait()
            }
            let start = state.beginRead()
            wake.unlock()
            guard let start else { return }
            let sample = read()
            wake.lock()
            let continueRunning = state.completeRead(start, sample: sample)
            wake.unlock()
            if !continueRunning { return }
        }
    }
    #endif
}

/// Hold the lease for as long as a panel is interested in process data.
/// Releasing the final lease invalidates any read still in flight.
public final class SamplingLease: Sendable {
    private let owner: ProcessSampler
    fileprivate init(_ owner: ProcessSampler) { self.owner = owner }
    public func request() { owner.request() }
    deinit { owner.unsubscribe() }
}
