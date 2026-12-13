#if os(macOS) || os(Windows) || os(Linux)
import Foundation
import Dispatch

/// Sequence numbers are allocated on arrival. An observer installed during
/// delivery must never receive samples captured before it subscribed.
struct DesktopPointerRing {
    struct Sample: Sendable {
        let sequence: UInt64
        let event: DesktopPointerEvent
    }
    private(set) var samples: [Sample] = []
    let capacity: Int

    init(capacity: Int = 1_024) { self.capacity = max(1, capacity) }

    mutating func push(_ event: DesktopPointerEvent, sequence: UInt64) {
        let sample = Sample(sequence: sequence, event: event)
        if samples.count == capacity {
            if event.kind == .move && samples.last?.event.kind == .move {
                samples[samples.count - 1] = sample
                return
            }
            // Prefer coalescing adjacent motion, then evict an isolated
            // move. Edges can only displace edges if no motion remains.
            if let oldest = samples.indices.dropLast().first(where: {
                samples[$0].event.kind == .move && samples[$0 + 1].event.kind == .move
            }) ?? samples.firstIndex(where: { $0.event.kind == .move }) {
                samples.remove(at: oldest)
            } else if event.kind == .move {
                return
            } else {
                samples.removeFirst()
            }
        }
        samples.append(sample)
    }

    mutating func take() -> [Sample] {
        let result = samples
        samples = []
        return result
    }
}

/// The X11 and Win32 readers only append a sample and signal a coalesced
/// wake. AppKit already invokes monitors on the UI thread.
final class DesktopPointerHub: @unchecked Sendable {
    typealias Sink = @Sendable (DesktopPointerEvent) -> Void
    typealias Observer = @Sendable (DesktopPointerEvent) throws -> Void
    typealias Stop = @Sendable () -> Void
    typealias Start = @Sendable (@escaping Sink) throws(DesktopPointerError) -> Stop

    static let shared = DesktopPointerBackend.hub()

    private final class Slot {
        let since: UInt64
        var callback: Observer?
        var invoking: Thread?
        var cancelled = false
        init(since: UInt64, callback: @escaping Observer) {
            self.since = since
            self.callback = callback
        }
    }

    private final class Installation: @unchecked Sendable {
        var executing = false
        var error: DesktopPointerError?
    }

    private let condition = NSCondition()
    private let direct: Bool
    private let start: Start
    private let onOwnerThread: @Sendable () -> Bool
    private let scheduleOnOwner: @Sendable (@escaping Stop) -> Void
    private var stop: Stop?
    private var pending: Installation?
    private var backendID: UInt64 = 0
    private var running = false
    private var epoch: UInt64 = 0
    private var waylandLoop = false
    private var wake: Waker?
    private var nextID: UInt64 = 0
    private var slots: [UInt64: Slot] = [:]
    private var sequence: UInt64 = 0
    private var ring = DesktopPointerRing()
    private var metrics = DesktopPointerMetrics()
    private var deferred: [Stop] = []

    init(direct: Bool = false, start: @escaping Start,
         onOwnerThread: @escaping @Sendable () -> Bool = { Thread.isMainThread },
         scheduleOnOwner: @escaping @Sendable (@escaping Stop) -> Void = { DispatchQueue.main.async(execute: $0) }) {
        self.direct = direct
        self.start = start
        self.onOwnerThread = onOwnerThread
        self.scheduleOnOwner = scheduleOnOwner
    }

    var wayland: Bool { condition.withLock { waylandLoop } }
    var watching: Bool { condition.withLock { stop != nil || pending != nil } }
    var primary: DesktopPointerMetrics { condition.withLock { metrics } }

    func updateDisplays(_ displays: [DisplayInfo]) {
        // During monitor migration one enumeration can be empty. Keep
        // the last coherent pair until a primary can be selected again.
        guard !displays.isEmpty else { return }
        let updated = DesktopPointerMetrics(displays: displays)
        condition.withLock { metrics = updated }
    }

    func begin(wake: Waker? = nil, wayland: Bool = false) {
        condition.withLock {
            running = true
            self.wake = wake
            waylandLoop = wayland
        }
    }

    func subscribe(_ callback: @escaping Observer) throws(DesktopPointerError) -> DesktopPointerSubscription {
        condition.lock()
        let run = epoch
        while running && run == epoch && stop == nil {
            let first = pending == nil
            let job = pending ?? Installation()
            pending = job
            if first || (direct && onOwnerThread() && !job.executing) {
                condition.unlock()
                if direct && !onOwnerThread() {
                    // The UI thread can service a worker's pending install
                    // inline if both try to subscribe in the same turn.
                    scheduleOnOwner { [weak self] in self?.install(job) }
                } else {
                    install(job)
                }
                condition.lock()
            }
            while pending === job { condition.wait() }
            if let error = job.error {
                condition.unlock()
                throw error
            }
        }
        guard running && run == epoch else {
            condition.unlock()
            throw .notRunning
        }
        nextID &+= 1
        let id = nextID
        slots[id] = Slot(since: sequence &+ 1, callback: callback)
        condition.unlock()
        return DesktopPointerSubscription { [self] in cancel(id) }
    }

    private func install(_ job: Installation) {
        condition.lock()
        guard pending === job, !job.executing else { condition.unlock(); return }
        job.executing = true
        backendID &+= 1
        let generation = backendID
        condition.unlock()
        var installed: Stop?
        var failure: DesktopPointerError?
        do {
            installed = try start { [weak self] event in self?.receive(event, from: generation) }
        } catch { failure = error }
        condition.lock()
        if pending === job {
            job.error = failure
            pending = nil
            stop = installed
            installed = nil
            condition.broadcast()
        }
        condition.unlock()
        installed?()
    }

    private func receive(_ event: DesktopPointerEvent, from generation: UInt64) {
        condition.lock()
        guard generation == backendID, running, stop != nil,
              slots.values.contains(where: { !$0.cancelled }) else { condition.unlock(); return }
        sequence &+= 1
        if direct {
            let sample = DesktopPointerRing.Sample(sequence: sequence, event: event)
            condition.unlock()
            dispatch(sample)
        } else {
            let signal = ring.samples.isEmpty ? wake : nil
            ring.push(event, sequence: sequence)
            condition.unlock()
            signal?.wake()
        }
    }

    func drain() {
        let samples = condition.withLock { ring.take() }
        for sample in samples { dispatch(sample) }
    }

    private func dispatch(_ sample: DesktopPointerRing.Sample) {
        let ordered = condition.withLock { slots.keys.sorted() }
        for id in ordered {
            condition.lock()
            guard running, let slot = slots[id], !slot.cancelled, slot.invoking == nil,
                  sample.sequence >= slot.since else { condition.unlock(); continue }
            slot.invoking = Thread.current
            condition.unlock()

            do { try slot.callback?(sample.event) }
            catch { FileHandle.standardError.write(Data("rune: desktop pointer observer threw an error\n".utf8)) }

            condition.lock()
            guard slot.cancelled else {
                slot.invoking = nil
                condition.broadcast()
                condition.unlock()
                continue
            }
            condition.unlock()
            finishCancellation(id, slot: slot)
        }
    }

    private func cancel(_ id: UInt64) {
        condition.lock()
        guard let slot = slots[id] else { condition.unlock(); return }
        slot.cancelled = true
        if let invoking = slot.invoking {
            if invoking !== Thread.current {
                while slots[id] != nil { condition.wait() }
            }
            condition.unlock()
            return
        }
        slot.invoking = Thread.current
        condition.unlock()
        finishCancellation(id, slot: slot)
    }

    /// Drop captures and release the native monitor outside the lock.
    /// A cancel from a different thread waits until both have completed.
    private func finishCancellation(_ id: UInt64, slot: Slot) {
        slot.callback = nil
        condition.lock()
        var release: Stop?
        if !slots.values.contains(where: { !$0.cancelled }) {
            release = stop
            stop = nil
            _ = ring.take()
        }
        let deferStop = direct && !onOwnerThread() && release != nil
        if deferStop, let pendingStop = release {
            deferred.append(pendingStop)
            release = nil
        }
        condition.unlock()
        if deferStop { scheduleOnOwner { [weak self] in self?.flushDeferred() } }
        release?()
        condition.lock()
        slots[id] = nil
        condition.broadcast()
        condition.unlock()
    }

    private func flushDeferred() {
        let removals = condition.withLock { let pending = deferred; deferred = []; return pending }
        for remove in removals { remove() }
    }

    func shutdown() {
        condition.lock()
        running = false
        waylandLoop = false
        metrics = DesktopPointerMetrics()
        epoch &+= 1
        let oldWake = wake
        wake = nil
        pending?.error = .notRunning
        pending = nil
        let ids = Array(slots.keys)
        let release = stop
        stop = nil
        _ = ring.take()
        condition.broadcast()
        condition.unlock()
        for id in ids { cancel(id) }
        release?()
        flushDeferred()
        withExtendedLifetime(oldWake) {}
    }
}
#endif
