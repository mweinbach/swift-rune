#if !os(WASI)
import Dispatch
import Foundation
import Testing
@testable import Rune

@Suite("Single-job presentation worker")
struct PresentWorkerTests {
    private struct JobError: Error, Equatable { var id: Int }
    private struct Record: Equatable {
        let id: Int
        let inline: Bool
    }
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [Record] = []
        private let owner = Thread.current

        func record(_ id: Int) {
            lock.withLock { log.append(Record(id: id, inline: Thread.current === owner)) }
        }
        var entries: [Record] { lock.withLock { log } }
    }

    @Test func startupThenOrderedJobsOnOneThreadAndWaitBarrier() throws {
        let log = Log()
        let worker = try #require(PresentWorker.spawnWithInit { log.record(-1) })
        for i in 0..<10 { try worker.run { log.record(i) } }
        try worker.wait()
        #expect(log.entries == (-1..<10).map { Record(id: $0, inline: false) })
        try worker.close()
        try worker.run { log.record(42) }
        #expect(log.entries.last == Record(id: 42, inline: true))
    }

    @Test func runReturnsBeforeCompletionAndDropJoinsTheLastJob() throws {
        let started = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        let log = Log()
        do {
            let worker = try #require(PresentWorker.spawn())
            try worker.run {
                started.signal()
                if gate.wait(timeout: .now() + 10) == .success { log.record(123) }
            }
            #expect(started.wait(timeout: .now() + 5) == .success)
            #expect(log.entries.isEmpty)
            gate.signal()
            withExtendedLifetime(worker) {}
        }
        #expect(log.entries == [Record(id: 123, inline: false)])
    }

    @Test func originalErrorCrossesToOwnerOnceAndLaterFailuresAreImmediate() throws {
        let log = Log()
        let worker = try #require(PresentWorker.spawn())
        try worker.run { throw JobError(id: 12) }
        #expect(throws: JobError(id: 12)) { try worker.run { log.record(0) } }
        #expect(log.entries.isEmpty)
        try worker.wait()
        #expect(throws: JobError(id: 23)) {
            try worker.run {
                log.record(1)
                throw JobError(id: 23)
            }
        }
        #expect(log.entries == [Record(id: 1, inline: true)])
        try worker.close()
    }

    @Test func allJobFailureAndWaitSequencesThroughLengthSix() throws {
        var walks = 0
        var count = 1
        for length in 0...6 {
            for sequence in 0..<count {
                let log = Log()
                let worker = try #require(PresentWorker.spawn())
                var history: [Record] = []
                var pending: Int?
                var inline = false
                var events = sequence
                for index in 0...length {
                    let kind = events % 3
                    events /= 3
                    let wait = kind == 2 || index == length
                    let fail = kind == 1
                    var expected = pending
                    if pending != nil {
                        inline = true
                        pending = nil
                    } else if !wait {
                        history.append(Record(id: index, inline: inline))
                        if fail {
                            if inline { expected = index }
                            else { pending = index }
                        }
                    }
                    var actual: Int?
                    do {
                        if index == length { try worker.close() }
                        else if wait { try worker.wait() }
                        else {
                            try worker.run {
                                log.record(index)
                                if fail { throw JobError(id: index) }
                            }
                        }
                    } catch let error as JobError {
                        actual = error.id
                    }
                    if expected != actual || ((inline || wait) && history != log.entries) {
                        Issue.record("worker diverged in sequence \(sequence) of length \(length), index \(index)")
                        return
                    }
                }
                walks += 1
            }
            count *= 3
        }
        #expect(walks == 1_093)
    }

    @Test func androidDisplayPriorityFallsBackWithoutDowngrading() {
        for current: Int32? in [nil, -10, -8, -6, -4, 0, 10] {
            for accepted: Int32? in [nil, -8, -4] {
                var attempted: [Int32] = []
                let result = PresentWorker.raiseAndroidPriority(current: current) { target in
                    attempted.append(target)
                    return accepted == target
                }
                let canRaise = (current ?? 0) > -8
                let fallback = canRaise && accepted != -8 && (current ?? 0) > -4
                #expect(attempted == (canRaise ? (fallback ? [-8, -4] : [-8]) : []))
                #expect(result == attempted.first { $0 == accepted })
            }
        }
    }
}
#endif
