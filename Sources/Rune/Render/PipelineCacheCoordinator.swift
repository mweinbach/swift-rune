#if os(Linux) || os(Android) || os(Windows) || canImport(Darwin)
import Foundation

extension PipelineCache {
    enum HandleEvent<Value> {
        case acquire
        case installReopened(Value, stale: Bool)
        case release(canReleaseNow: Bool)
        case saveDrained
    }

    enum HandleEffect<Value> {
        case use(Value, discard: Value?)
        case reopen
        case retryReopen(discard: Value)
        case dropOutsideLock(Value)
        case deferUntilSaved
        case noop
    }

    enum HandleState<Value> {
        case open(Value)
        case released

        mutating func step(_ event: HandleEvent<Value>) -> HandleEffect<Value> {
            switch (self, event) {
            case (.open(let handle), .acquire): return .use(handle, discard: nil)
            case (.released, .acquire): return .reopen
            case (.released, .installReopened(let candidate, true)): return .retryReopen(discard: candidate)
            case (.released, .installReopened(let candidate, false)):
                self = .open(candidate)
                return .use(candidate, discard: nil)
            case (.open(let handle), .installReopened(let redundant, _)):
                return .use(handle, discard: redundant)
            case (.open(let handle), .release(true)), (.open(let handle), .saveDrained):
                self = .released
                return .dropOutsideLock(handle)
            case (.open, .release(false)): return .deferUntilSaved
            case (.released, .release), (.released, .saveDrained): return .noop
            }
        }
    }

    /// A completion can beat publication of the worker reference. Joining
    /// waits on the condition and never spins on Thread.isFinished.
    final class Worker: @unchecked Sendable {
        private let condition = NSCondition()
        private var completed = false

        init(_ work: @escaping @Sendable () -> Void) {
            let thread = Thread {
                work()
                self.condition.lock()
                self.completed = true
                self.condition.broadcast()
                self.condition.unlock()
            }
            thread.name = "rune-pipeline-cache"
            thread.start()
        }

        func join() {
            condition.lock()
            while !completed { condition.wait() }
            condition.unlock()
        }

        func join(until deadline: Date) -> Bool {
            condition.lock()
            defer { condition.unlock() }
            while !completed {
                if !condition.wait(until: deadline) { return completed }
            }
            return true
        }
    }

    /// One writer per cache. Activity invalidates a deferred release, even
    /// when a second borrower returns without adding a pipeline.
    final class SaveCoordinator: @unchecked Sendable {
        enum Release: Equatable {
            case releaseNow
            case flushThenRelease(ticket: UInt64)
            case deferredToSave
            case pinned
            case shuttingDown
        }

        enum Spawn {
            case start(generation: UInt64, previous: Worker?)
            case alreadyClean(UInt64)
            case skip
        }

        enum Finish: Equatable {
            case again(UInt64)
            case done(ticket: UInt64?)
        }

        enum FinishSpawn: Equatable {
            case done
            case release(UInt64)
            case respawn(ticket: UInt64?)
        }

        private enum Phase { case idle, spawning, running, shutdown }
        private enum Outcome { case running, finished, aborted }

        private let lock = NSCondition()
        private var phase: Phase = .idle
        private var publicationPending = false
        private var spawnOutcome: Outcome = .running
        private var worker: Worker?
        private var releaseWhenIdle: UInt64?
        private var dirty: UInt64 = 0
        private var flushed: UInt64 = 0
        private var activity: UInt64 = 0
        private var reopened: UInt64 = 0
        private var activeBorrows = 0
        private var pinnedExternal = false
        private var lastHash: [UInt8]?

        init(initialHash: [UInt8]? = nil) { lastHash = initialHash }

        private var unpinned: Bool { !pinnedExternal && activeBorrows == 0 }
        private var clean: Bool { dirty == flushed }
        private var finishedEarly: Bool { phase == .spawning && spawnOutcome == .finished }

        var reopenGeneration: UInt64 { lock.withLock { reopened } }
        var hasPending: Bool { lock.withLock { phase == .idle && !clean } }
        var isShutdown: Bool { lock.withLock { phase == .shutdown } }

        private func touch() {
            activity &+= 1
            releaseWhenIdle = nil
        }

        func markDirty() { lock.withLock { dirty &+= 1; touch() } }
        func beginBorrow() { lock.withLock { activeBorrows += 1; touch() } }
        func endBorrow() { lock.withLock { activeBorrows = max(0, activeBorrows - 1) } }
        func pinExternal() { lock.withLock { pinnedExternal = true; touch() } }

        func noteReopened(loadedHash: [UInt8]?, expectedGeneration: UInt64, external: Bool) {
            lock.withLock {
                if external { pinnedExternal = true } else { activeBorrows += 1 }
                touch()
                if loadedHash == nil && clean && reopened == expectedGeneration { lastHash = nil }
            }
        }

        func requestRelease() -> Release {
            lock.withLock {
                guard phase != .shutdown else { return .shuttingDown }
                guard unpinned else { return .pinned }
                if phase == .idle { return clean ? .releaseNow : .flushThenRelease(ticket: activity) }
                if finishedEarly && clean { return .releaseNow }
                if phase != .spawning || spawnOutcome != .aborted { releaseWhenIdle = activity }
                return .deferredToSave
            }
        }

        func canRelease(_ ticket: UInt64) -> Bool {
            lock.withLock { (phase == .idle || finishedEarly) && unpinned && clean && activity == ticket }
        }

        func clearUnpersistableDirty(_ ticket: UInt64) -> Bool {
            lock.withLock {
                guard phase == .idle, unpinned, activity == ticket else { return false }
                flushed = dirty
                return true
            }
        }

        func tryBeginFlush() -> UInt64? {
            lock.withLock {
                guard phase == .idle && !clean else { return nil }
                phase = .running
                releaseWhenIdle = nil
                return dirty
            }
        }

        func tryBeginSpawn(ticket: UInt64? = nil) -> Spawn {
            lock.withLock {
                guard phase != .shutdown else { return .skip }
                let eligible = unpinned && ticket == activity ? ticket : nil
                if phase != .idle {
                    if let eligible {
                        if finishedEarly && clean { return .alreadyClean(eligible) }
                        if phase != .spawning || spawnOutcome != .aborted { releaseWhenIdle = eligible }
                    }
                    return .skip
                }
                if clean { return eligible.map(Spawn.alreadyClean) ?? .skip }
                let previous = worker
                worker = nil
                phase = .spawning
                publicationPending = true
                spawnOutcome = .running
                releaseWhenIdle = eligible
                return .start(generation: dirty, previous: previous)
            }
        }

        func finishSpawn(_ newWorker: Worker?) -> FinishSpawn {
            lock.withLock {
                guard publicationPending else { return .done }
                publicationPending = false
                lock.broadcast()
                worker = newWorker
                if phase == .shutdown { return .done }
                guard newWorker != nil && spawnOutcome != .aborted else {
                    phase = .idle
                    releaseWhenIdle = nil
                    return .done
                }
                if spawnOutcome == .running {
                    phase = .running
                    return .done
                }
                phase = .idle
                let ticket = unpinned && releaseWhenIdle == activity ? releaseWhenIdle : nil
                releaseWhenIdle = nil
                if !clean { return .respawn(ticket: ticket) }
                return ticket.map(FinishSpawn.release) ?? .done
            }
        }

        /// Normal application shutdown can be followed by a new native
        /// session in the same process. Keep the coordinator reusable here.
        func waitForDrain(until deadline: Date) -> Bool {
            // finishStep publishes the clean generation before the worker
            // drops any deferred native resources. Join outside the state
            // lock so the worker can finish that last release.
            while true {
                lock.lock()
                while publicationPending || phase == .running {
                    if !lock.wait(until: deadline), publicationPending || phase == .running {
                        lock.unlock()
                        return false
                    }
                }
                let current = worker
                lock.unlock()
                guard current?.join(until: deadline) != false else { return false }
                let drained = lock.withLock { () -> Bool? in
                    guard worker === current, !publicationPending, phase != .running else { return nil }
                    return clean
                }
                if let drained { return drained }
                if deadline <= Date() { return false }
            }
        }

        func markShutdown() {
            lock.withLock {
                phase = .shutdown
                lock.broadcast()
            }
        }

        func shutdownAndJoin() {
            lock.lock()
            phase = .shutdown
            lock.broadcast()
            while publicationPending { lock.wait() }
            let previous = worker
            worker = nil
            lock.unlock()
            previous?.join()
        }

        func shouldWrite(_ hash: [UInt8]) -> Bool { lock.withLock { lastHash != hash } }

        func clearLastHash() {
            lock.withLock {
                lastHash = nil
                reopened &+= 1
            }
        }

        func finishStep(generation: UInt64, outcome: SyncOutcome) -> Finish {
            lock.withLock {
                defer { lock.broadcast() }
                switch outcome {
                case .persisted(let hash, let wrote):
                    flushed = generation
                    lastHash = hash
                    if wrote { reopened &+= 1 }
                case .cleared:
                    flushed = generation
                case .failed:
                    cancelSave()
                    return .done(ticket: nil)
                }
                if phase == .shutdown { return .done(ticket: nil) }
                if !clean { return .again(dirty) }
                let ticket = unpinned && releaseWhenIdle == activity ? releaseWhenIdle : nil
                releaseWhenIdle = nil
                if phase == .running { phase = .idle }
                else if phase == .spawning { spawnOutcome = .finished }
                return .done(ticket: ticket)
            }
        }

        private func cancelSave() {
            releaseWhenIdle = nil
            if phase == .spawning { spawnOutcome = .aborted }
            else if phase == .running { phase = .idle }
        }

        func abortFlush() { lock.withLock { cancelSave(); lock.broadcast() } }
    }
}

extension PipelineCache.HandleEffect: Equatable where Value: Equatable {}
#endif
