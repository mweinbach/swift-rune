// crates/rune/src/tooling/record.rs
import Foundation

/// Bounded producer/consumer channel. Every job retains its own pixels and
/// geometry. A producer that outruns its workers waits for a queue slot.
final class HeadlessWriteQueue {
    typealias Job = @Sendable () throws -> Void
    static let depth = 3

    #if !os(WASI)
    private final class Channel: @unchecked Sendable {
        let condition = NSCondition()
        let capacity: Int
        var jobs = [Job]()
        var active: Int
        var closed = false
        var failure: (any Error)?

        init(capacity: Int, workers: Int) {
            self.capacity = capacity
            self.active = workers
            jobs.reserveCapacity(capacity)
        }

        func send(_ job: @escaping Job) throws {
            condition.lock()
            defer { condition.unlock() }
            while jobs.count >= capacity && failure == nil && !closed { condition.wait() }
            if let failure { throw failure }
            guard !closed else { throw ToolingError.invalidArgument("Headless output is closed") }
            jobs.append(job)
            condition.broadcast()
        }

        private func take() -> Job? {
            condition.lock()
            defer { condition.unlock() }
            while jobs.isEmpty && !closed && failure == nil { condition.wait() }
            guard failure == nil, !jobs.isEmpty else { return nil }
            let job = jobs.removeFirst()
            condition.broadcast()
            return job
        }

        func run() {
            do {
                while let job = take() {
                    #if canImport(ObjectiveC)
                    try autoreleasepool(invoking: job)
                    #else
                    try job()
                    #endif
                }
            } catch {
                condition.lock()
                if failure == nil { failure = error }
                // Later frames cannot follow a failed one. Drop the captures
                // outside the lock so their destructors can run safely.
                var remaining = [Job]()
                swap(&jobs, &remaining)
                condition.broadcast()
                condition.unlock()
                remaining.removeAll()
            }
            condition.lock()
            active -= 1
            condition.broadcast()
            condition.unlock()
        }

        func close() throws {
            condition.lock()
            defer { condition.unlock() }
            closed = true
            condition.broadcast()
            while active > 0 { condition.wait() }
            if let failure { throw failure }
        }
    }

    private let channel: Channel

    init(name: String, capacity: Int = depth, workers: Int = 1) {
        let count = max(1, workers)
        let channel = Channel(capacity: max(1, capacity), workers: count)
        self.channel = channel
        for _ in 0..<count {
            Thread.detachNewThread {
                Thread.current.name = name
                channel.run()
            }
        }
    }

    func submit(_ job: @escaping Job) throws { try channel.send(job) }
    func finish() throws { try channel.close() }
    deinit { try? channel.close() }
    #else
    // WASI Preview 1 has no native worker threads.
    init(name: String, capacity: Int = depth, workers: Int = 1) {}
    func submit(_ job: @escaping Job) throws { try job() }
    func finish() throws {}
    #endif
}

/// The process handle is private to one serial writer. The producer
/// transfers ownership at creation and only enqueues immutable byte arrays.
final class HeadlessMovieWriter {
    private final class Worker: @unchecked Sendable {
        let encoder: ToolingVideoEncoder
        init(_ encoder: ToolingVideoEncoder) { self.encoder = encoder }
    }

    private let worker: Worker
    private let queue = HeadlessWriteQueue(name: "rune-video")

    init(_ encoder: ToolingVideoEncoder) { worker = Worker(encoder) }

    func writeFrameBytes(_ bytes: [UInt8]) throws {
        try queue.submit { [worker] in try worker.encoder.writeFrameBytes(bytes) }
    }

    func finish() throws {
        try queue.submit { [worker] in _ = try worker.encoder.finish() }
        try queue.finish()
    }
}
