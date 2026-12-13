import Foundation

/// Requests waiting for one decoder share a single job. The caller holds the
/// player's control lock while submitting, consuming or retiring a request.
struct ApplePosterSlot {
    struct Request: Sendable, Equatable {
        let attempt: UInt64
        let generation: UInt64
        let at: Double
        let wantsFrame: Bool
    }

    private var sequence: UInt64 = 0
    private var wanted: Request?
    private(set) var current: Request?
    private(set) var busy = false

    /// Returns true only for the caller that needs to enqueue a worker.
    mutating func request(at: Double, generation: UInt64, wantsFrame: Bool) -> Bool {
        if let current, current.generation == generation && current.at == at && current.wantsFrame == wantsFrame {
            return false
        }
        sequence &+= 1
        let request = Request(attempt: sequence, generation: generation, at: at, wantsFrame: wantsFrame)
        current = request
        wanted = request
        guard !busy else { return false }
        busy = true
        return true
    }

    mutating func next() -> Request? {
        let request = wanted
        wanted = nil
        if request == nil { busy = false }
        return request
    }

    mutating func finish(_ request: Request) -> Bool {
        guard current?.attempt == request.attempt else { return false }
        current = nil
        return true
    }

    mutating func fail() -> Request? {
        busy = false
        defer { wanted = nil }
        return wanted
    }

    mutating func cancel() {
        current = nil
        wanted = nil
    }
}

#if !os(WASI)
/// Bounded, FIFO poster and metadata queue. A scroll through many video rows
/// should neither create a thread per row nor retain players after dismissal.
final class ApplePosterPool: @unchecked Sendable {
    typealias Work = @Sendable () -> Void
    typealias Spawn = @Sendable (@escaping Work) -> Bool

    private struct Job {
        let isLive: @Sendable () -> Bool
        let run: Work
        let fail: Work
    }

    private let lock = NSLock()
    private let limit: Int
    private let spawn: Spawn
    private var jobs: [Job] = []
    private var workers = 0

    init(maxWorkers: Int, spawn: @escaping Spawn = { worker in
        DispatchQueue.global(qos: .userInitiated).async(execute: worker)
        return true
    }) {
        self.limit = max(1, maxWorkers)
        self.spawn = spawn
    }

    func enqueue(isLive: @escaping @Sendable () -> Bool, run: @escaping Work, fail: @escaping Work) {
        // isLive only tests a weak reference. Release discarded closures after
        // unlocking so a captured resource can enqueue more work in deinit.
        var dropped: [Job] = []
        let start = lock.withLock {
            jobs.removeAll { job in
                if job.isLive() { return false }
                dropped.append(job)
                return true
            }
            jobs.append(Job(isLive: isLive, run: run, fail: fail))
            guard workers < limit else { return false }
            workers += 1
            return true
        }
        withExtendedLifetime(dropped) {}
        guard start, !spawn({ self.drain() }) else { return }
        let stranded: [Job] = lock.withLock {
            workers -= 1
            guard workers == 0 else { return [] }
            defer { jobs.removeAll() }
            return jobs
        }
        for job in stranded where job.isLive() { job.fail() }
    }

    private func next() -> Job? {
        lock.withLock {
            if !jobs.isEmpty { return jobs.removeFirst() }
            workers -= 1
            return nil
        }
    }

    private func drain() {
        while let job = next() {
            if job.isLive() { job.run() }
        }
    }

    var counts: (workers: Int, queued: Int) {
        lock.withLock { (workers, jobs.count) }
    }
}
#endif
