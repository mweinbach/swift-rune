#if canImport(Dispatch) && !os(WASI)
import Dispatch
import Foundation

/// A renderer uses one worker per device. A pixel-format switch can
/// invalidate a pipeline even when its shader source is unchanged.
struct ElementShaderPipelineKey: Equatable, Hashable, Sendable {
    let contentHash: UInt64
    let format: UInt64
}

final class ElementShaderCompileToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.withLock { cancelled } }
    fileprivate func cancel() { lock.withLock { cancelled = true } }
}

/// Priority and deduplication for custom fragment pipelines. Cache and
/// renderer state stay on the drawing thread. The serial compiler owns
/// snapshots of immutable build inputs and publishes only its results.
final class ElementShaderWorker<Product: Sendable> {
    typealias Key = ElementShaderPipelineKey
    typealias Build = @Sendable (ElementShaderCompileToken) throws -> Product
    typealias Answer = Result<Product, Error>

    enum Priority { case demand, prewarm }
    enum EnqueueStatus { case ready, pending, spawnFailed }
    enum WaitOutcome { case settled, compileLocally, notTracked }

    struct Completed {
        let key: Key
        let outcome: Answer
    }

    private struct Queued {
        let key: Key
        var priority: Priority
        var wake: Waker?
        let build: Build
    }

    private final class Core: @unchecked Sendable {
        let lock = NSCondition()
        let queue = DispatchQueue(label: "rune.element-shader", qos: .utility)
        let onWorker = DispatchSpecificKey<UInt8>()
        let token = ElementShaderCompileToken()
        var pending: [Queued] = []
        var inFlight: (key: Key, wake: Waker?)?
        var completed: [Completed] = []
        var watched: Set<UInt64> = []
        weak var watchWake: Waker?
        var running = false
        var shutdown = false
        var ticket: UInt64 = 0
        var dispatchedFormat: UInt64?
        var pendingTicket: UInt64?


        init() { queue.setSpecific(key: onWorker, value: 1) }

        func enqueue(_ job: Queued, ticket expected: UInt64? = nil) -> EnqueueStatus {
            // A superseded waker may release a capture whose deinit calls
            // back into a renderer. Drop it after releasing the lock.
            var oldWake: Waker?
            lock.lock()
            defer {
                lock.unlock()
                withExtendedLifetime(oldWake) {}
            }
            guard !shutdown, !token.isCancelled else { return .spawnFailed }
            if let expected, ticket != expected { return .spawnFailed }
            if completed.contains(where: { $0.key == job.key }) { return .ready }
            if inFlight?.key == job.key {
                if let wake = job.wake {
                    oldWake = inFlight?.wake
                    inFlight?.wake = wake
                }
                return .pending
            }
            let index = pending.firstIndex { $0.key == job.key }
            var queued = job
            if let index {
                queued = pending.remove(at: index)
                if let wake = job.wake {
                    oldWake = queued.wake
                    queued.wake = wake
                }
                guard queued.priority == .prewarm, job.priority == .demand else {
                    pending.insert(queued, at: index)
                    return .pending
                }
                queued.priority = .demand
            }
            if queued.priority == .demand, let first = pending.firstIndex(where: { $0.priority == .prewarm }) {
                pending.insert(queued, at: first)
            } else {
                pending.append(queued)
            }
            if !running {
                running = true
                queue.async { [self] in run() }
            }
            return .pending
        }

        private func next() -> Queued? {
            lock.lock()
            defer { lock.unlock() }
            guard !shutdown, !pending.isEmpty else {
                running = false
                lock.broadcast()
                return nil
            }
            let job = pending.removeFirst()
            inFlight = (job.key, job.wake)
            return job
        }

        private func run() {
            while let job = next() {
                #if canImport(ObjectiveC)
                let answer = autoreleasepool { Result { try job.build(token) } }
                #else
                let answer = Result { try job.build(token) }
                #endif
                lock.lock()
                let wake = inFlight?.wake
                let observer = watched.contains(job.key.contentHash) ? watchWake : nil
                inFlight = nil
                let publish = !shutdown && !token.isCancelled
                if publish { completed.append(Completed(key: job.key, outcome: answer)) }
                lock.broadcast()
                lock.unlock()
                if publish {
                    wake?.wake()
                    if wake !== observer { observer?.wake() }
                }
            }
        }

        func shutdownAndJoin() {
            token.cancel()
            lock.lock()
            shutdown = true
            let abandoned = (pending, completed)
            pending = []
            completed = []
            lock.broadcast()
            lock.unlock()
            withExtendedLifetime(abandoned) {}
            // A wake may release the last renderer reference on this
            // queue. The loop retains Core until it observes shutdown.
            if DispatchQueue.getSpecific(key: onWorker) == nil {
                queue.sync {}
            }
        }
    }

    private let core = Core()
    private(set) var prewarmSpecs: [ShaderSpec] = []

    deinit { core.shutdownAndJoin() }

    @discardableResult
    func enqueue(_ key: Key, priority: Priority, wake: Waker? = nil, build: @escaping Build) -> EnqueueStatus {
        core.enqueue(Queued(key: key, priority: priority, wake: wake, build: build))
    }

    /// Synchronous captures can steal still-queued builds. Only wait for
    /// a pipeline if that exact build is already inside the compiler.
    func waitFor(_ key: Key) -> WaitOutcome {
        core.lock.lock()
        if let index = core.pending.firstIndex(where: { $0.key == key }) {
            let removed = core.pending.remove(at: index)
            core.lock.unlock()
            withExtendedLifetime(removed) {}
            return .compileLocally
        }
        while !core.shutdown, core.inFlight?.key == key { core.lock.wait() }
        let settled = core.completed.contains(where: { $0.key == key })
        core.lock.unlock()
        return settled ? .settled : .notTracked
    }

    func drainCompleted() -> [Completed] {
        core.lock.withLock {
            let jobs = core.completed
            core.completed = []
            return jobs
        }
    }

    func setWatchedHashes(_ hashes: [UInt64], wake: Waker?) {
        core.lock.withLock {
            core.watched = Set(hashes)
            core.watchWake = wake
        }
    }

    func cancelPending() {
        let abandoned = core.lock.withLock {
            core.ticket &+= 1
            core.pendingTicket = nil
            core.dispatchedFormat = nil
            let abandoned = (core.pending, core.completed)
            core.pending = []
            core.completed = []
            return abandoned
        }
        withExtendedLifetime(abandoned) {}
    }

    func cancelPrewarmOnly() {
        let abandoned = core.lock.withLock {
            core.ticket &+= 1
            core.pendingTicket = nil
            core.dispatchedFormat = nil
            let previous = core.pending
            core.pending.removeAll { $0.priority == .prewarm }
            return previous
        }
        withExtendedLifetime(abandoned) {}
    }

    func setPrewarmSpecs(_ specs: some Sequence<ShaderSpec>) {
        let unique = dedupPrewarmSpecs(specs)
        if unique == prewarmSpecs { return }
        prewarmSpecs = unique
        cancelPrewarmOnly()
    }

    func takePrewarmBatch(for format: UInt64) -> [ShaderSpec] {
        guard !prewarmSpecs.isEmpty else { return [] }
        return core.lock.withLock {
            guard core.dispatchedFormat != format else { return [] }
            core.dispatchedFormat = format
            core.ticket &+= 1
            core.pendingTicket = nil
            return prewarmSpecs
        }
    }

    /// Reserve jobs on the drawing thread but submit them only after the
    /// first successful presentation. A stale completion cannot requeue
    /// work after a format or spec change, even on another thread.
    func afterPresentation(_ jobs: [(Key, Build)]) -> (@Sendable (Bool) -> Void)? {
        guard !jobs.isEmpty else { return nil }
        let ticket = core.lock.withLock {
            core.pendingTicket = core.ticket
            return core.ticket
        }
        return { [weak core] succeeded in
            guard let core else { return }
            let launch = core.lock.withLock {
                guard core.pendingTicket == ticket else { return false }
                core.pendingTicket = nil
                if !succeeded { core.dispatchedFormat = nil }
                return succeeded
            }
            if launch {
                for (key, build) in jobs {
                    _ = core.enqueue(Queued(key: key, priority: .prewarm, wake: nil, build: build), ticket: ticket)
                }
            }
        }
    }

    var hasLiveThread: Bool { core.lock.withLock { core.running } }

    func waitAll() {
        core.lock.lock()
        while !core.shutdown, core.running { core.lock.wait() }
        core.lock.unlock()
    }

    func shutdownAndJoin() { core.shutdownAndJoin() }
}
#endif
