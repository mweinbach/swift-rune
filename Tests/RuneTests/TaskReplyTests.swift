import Foundation
import Testing
@testable import Rune

@Suite("One-shot task replies", .serialized)
struct TaskReplyTests {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func increment() { lock.withLock { count += 1 } }
    }

    private final class Token: Sendable {
        let onDrop: @Sendable () -> Void
        init(_ onDrop: @escaping @Sendable () -> Void) { self.onDrop = onDrop }
        deinit { onDrop() }
    }

    private enum Failed: Error { case expected }

    @Test func earlyTakeLeavesWakeAndDeliveryIntact() throws {
        var job: (@Sendable () -> Void)?
        let count = Counter()
        let reply = try RuneTask.spawnReply(name: "early", wake: Waker { count.increment() },
                                            submit: { _, run in job = run }) { 42 }
        #expect(reply.take() == nil)
        #expect(reply.isPending)
        #expect(reply.debugDescription == "Reply(pending: true)")
        job?()
        job = nil
        #expect(!reply.isPending)
        #expect(reply.debugDescription == "Reply(pending: false)")
        #expect(count.value == 1)
        #expect(reply.take() == .success(42))
        #expect(reply.take() == nil)
        #expect(!reply.isPending)
    }

    @Test func discardedJobsWakeOnlyAfterSubmissionSucceeds() throws {
        let count = Counter()
        let wake = Waker { count.increment() }
        #expect(throws: Failed.expected) {
            try RuneTask.spawnReply(name: "failed", wake: wake,
                                    submit: { _, _ in throw Failed.expected }) { 4 }
        }
        #expect(count.value == 0)
        let disconnected = try RuneTask.spawnReply(name: "dropped", wake: wake,
                                                   submit: { _, _ in }) { 9 }
        #expect(disconnected.take() == .failure(.disconnected))
        #expect(disconnected.take() == nil)
        #expect(count.value == 1)
        var held: (@Sendable () -> Void)?
        let accepted = try RuneTask.spawnReply(name: "accepted", wake: wake,
                                               submit: { _, job in held = job }) { 7 }
        #expect(held != nil)
        #expect(count.value == 1)
        held = nil
        #expect(count.value == 2)
        #expect(accepted.take() == .failure(.disconnected))
        #expect(ReplyError.disconnected.description == "background task ended without delivering a reply")
    }

    @Test(arguments: [false, true])
    func releaseBeforeExecutionKeepsJobWithoutWake(_ throwing: Bool) throws {
        let wakes = Counter(), jobs = Counter(), dropped = Counter()
        var run: (@Sendable () -> Void)?
        var handle: Reply<Token>? = try RuneTask.spawnReply(name: "run", wake: Waker { wakes.increment() },
                                                           submit: { _, job in run = job }) {
            jobs.increment()
            if throwing { throw Failed.expected }
            return Token { dropped.increment() }
        }
        #expect(handle?.isPending == true)
        handle = nil
        run?()
        #expect(jobs.value == 1)
        #expect(wakes.value == 0)
        #expect(dropped.value == (throwing ? 0 : 1))
    }

    @Test func completionBeforeAcceptanceCanBeDiscarded() throws {
        let dropped = Counter(), wakes = Counter()
        var handle = try Optional(RuneTask.spawnReply(name: "inline", wake: Waker { wakes.increment() },
                                                       submit: { _, run in run() }) {
            Token { dropped.increment() }
        })
        #expect(wakes.value == 1)
        #expect(handle?.isPending == false)
        #expect(dropped.value == 0)
        handle = nil
        #expect(dropped.value == 1)
    }

    @Test func throwingWorkDeliversOneFailure() throws {
        let count = Counter()
        let reply: Reply<Int> = try RuneTask.spawnReply(name: "throw", wake: Waker { count.increment() },
                                                        submit: { _, run in run() }) {
            throw Failed.expected
        }
        #expect(reply.take() == .failure(.panicked))
        #expect(reply.take() == nil)
        #expect(count.value == 1)
        #expect(ReplyError.panicked.description == "background task panicked")
    }

    #if !os(WASI)
    @Test func workerDeliversWithAndWithoutWake() throws {
        let enter = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
        let wake = DispatchSemaphore(value: 0)
        let reply = try RuneTask.spawnReply(name: "reply", wake: Waker { wake.signal() }) {
            enter.signal()
            _ = resume.wait(timeout: .now() + 5)
            return "done"
        }
        #expect(enter.wait(timeout: .now() + 5) == .success)
        #expect(reply.isPending)
        #expect(reply.take() == nil)
        resume.signal()
        #expect(wake.wait(timeout: .now() + 5) == .success)
        #expect(reply.take() == .success("done"))
        #expect(reply.take() == nil)
        let unwoken = try RuneTask.spawnReply(name: "quiet") { 23 }
        let timeout = Date().addingTimeInterval(5)
        while unwoken.isPending && Date() < timeout { Thread.sleep(forTimeInterval: 0.001) }
        #expect(unwoken.take() == .success(23))
    }
    #endif
}
