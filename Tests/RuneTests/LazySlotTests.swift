import Foundation
import Testing
@testable import Rune

private final class LazyWakeCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func bump() { lock.withLock { count += 1 } }
    func waker() -> Waker { Waker { self.bump() } }
}

@Suite("Lazy loading on a virtual clock")
struct LazySlotTests {
    private typealias Slot = LazySlot<Int, String>

    @Test func idleLoadingReadyAndExplicitReload() throws {
        let count = LazyWakeCount()
        let slot = Slot(waker: count.waker())
        #expect(slot.isIdle)
        #expect(slot.reset() == .init())
        let step = slot.load(at: 1)
        let attempt = try #require(step.startedAttempt)
        #expect(step.changed && slot.isLoading)
        #expect(step.effects.array == [.startLoad(attempt), .wakeAt(31)])
        #expect(slot.load(at: 2) == .init())
        let completion = slot.resolve(attempt, 17)
        #expect(completion.changed && completion.cancelsWake)
        #expect(slot.isReady && slot.value == 17 && slot.activeAttempt == nil)
        #expect(count.value == 1)
        #expect(slot.poll(at: 100) == .init())
        #expect(slot.retry(at: 100) == .init())
        slot.withValue { $0 += 2 }
        #expect(slot.value == 19)
        #expect(slot.reload(at: 100).changed)
        #expect(slot.activeAttempt != attempt)
        #expect(slot.reset().cancelsWake && slot.isIdle)
        #expect(slot.nextWakeAt == nil)
        #expect(count.value == 1)
    }

    @Test func deadlineRetryReadyAndResetDiscardOlderWorkers() throws {
        let count = LazyWakeCount()
        let slot = Slot(.init(deadline: .seconds(2)), waker: count.waker())
        let original = try #require(slot.load(at: 2).startedAttempt)
        let stale = slot.completer(original)
        #expect(slot.poll(at: 3.999) == .init())
        #expect(slot.poll(at: 4).cancelsWake)
        #expect(slot.error == .timedOut && count.value == 1)
        #expect(!stale.isCurrent && !stale.resolve(4))
        let second = try #require(slot.retry(at: 5).startedAttempt)
        let pending = slot.completer(second)
        #expect(pending.resolve(5))
        let fresh = slot.retry(at: 6)
        #expect(!fresh.changed && fresh.wakeAt == 8)
        #expect(slot.poll(at: 6) == .init() && slot.value == nil)
        #expect(!pending.reject("late"))
        #expect(slot.resolve(second, 0) == .init())
        let third = try #require(fresh.startedAttempt)
        let resetReply = slot.completer(third)
        #expect(slot.reset().changed)
        #expect(!resetReply.isCurrent && !resetReply.resolve(6))
        #expect(count.value == 2)
        slot.options.deadline = nil
        let last = try #require(slot.load(at: 7).startedAttempt)
        #expect(slot.nextWakeAt == nil)
        #expect(slot.resolve(last, 7).changed)
        #expect(count.value == 3 && slot.value == 7)
    }

    @Test func clampedExponentialRetriesKeepTheLoadingView() throws {
        let slot = Slot(.init(deadline: .seconds(1)).withMaxRetries(2)
            .withBackoff(.milliseconds(250), max: .milliseconds(400)))
        let first = try #require(slot.load(at: 0).startedAttempt)
        let retry = slot.fail(first, "busy", at: 0.25)
        #expect(!retry.changed && retry.wakeAt == 0.5)
        #expect(slot.isWaitingRetry && slot.retriesUsed == 1 && slot.activeAttempt == nil)
        #expect(slot.poll(at: 0.49) == .init())
        let step = slot.poll(at: 0.5)
        #expect(!step.changed && step.startedAttempt != nil && step.wakeAt == 1.5)
        let delayed = slot.poll(at: 1.5)
        #expect(!delayed.changed && delayed.wakeAt == 1.9 && slot.retriesUsed == 2)
        let last = try #require(slot.poll(at: 1.9).startedAttempt)
        #expect(slot.fail(last, "offline", at: 2).changed)
        #expect(slot.error == .load("offline") && slot.retriesUsed == 0)
        #expect(slot.error?.intoLoad() == "offline" && slot.error?.isTimeout == false)
    }

    @Test func zeroBackoffClockAndCounterBoundaries() throws {
        let slot = Slot(.init(maxRetries: 1, initialBackoff: .zero))
        let first = try #require(slot.load(at: 0).startedAttempt)
        let step = slot.fail(first, "busy", at: 2)
        #expect(!step.changed && step.startedAttempt != first && step.wakeAt == 32)
        #expect(slot.reload(at: .nan).cancelsWake)
        #expect(slot.nextWakeAt == nil && slot.poll(at: .infinity) == .init())
        let attempt = try #require(slot.activeAttempt)
        #expect(slot.completer(attempt).resolve(12))
        #expect(slot.poll(at: .nan).changed && slot.value == 12)
        #expect(Slot.nextAttempt(after: .max).rawValue == 1)
        #expect(Slot.nextAttempt(after: UInt64(UInt32.max)).rawValue == 4_294_967_296)
        let options = LazyOptions().withBackoff(.nanoseconds(1), max: .seconds(10))
        #expect(options.backoffFor(0) == .zero)
        #expect(options.backoffFor(33) == .nanoseconds(4_294_967_296))
        #expect(options.backoffFor(UInt32.max) == .seconds(10))
        #expect(options.withBackoff(.seconds(5), max: .seconds(1)).backoffFor(1) == .seconds(1))
        let large: Duration = .seconds(Int64.max)
        #expect(options.withBackoff(.nanoseconds(1), max: large).backoffFor(.max) == large)
    }

    @Test func zeroAndUnissuedAttemptsAreNeverArmed() throws {
        let slot = Slot()
        let zero = LazyAttempt(0)
        let future = slot.completer(LazyAttempt(1))
        #expect(!slot.completer(zero).resolve(1))
        let attempt = try #require(slot.load(at: 1).startedAttempt)
        #expect(!future.isCurrent && !future.resolve(5))
        #expect(!slot.completer(zero).reject("no"))
        #expect(slot.resolve(zero, 2) == .init())
        #expect(slot.fail(zero, "no", at: 3) == .init())
        #expect(slot.activeAttempt == attempt)
        #expect(slot.resolve(attempt, 3).changed && slot.value == 3)
    }

    @Test func queuedReplyPrecedesTimeoutAndWakesOnlyOnce() throws {
        let count = LazyWakeCount()
        let slot = Slot(.init(deadline: .seconds(1)))
        let attempt = try #require(slot.load(at: 0).startedAttempt)
        slot.setWaker(count.waker())
        let first = slot.completer(attempt)
        let second = slot.completer(attempt)
        #expect(first.isCurrent && second.isCurrent)
        #expect(first.resolve(23))
        #expect(!first.isCurrent && !second.isCurrent)
        #expect(!second.resolve(24) && !first.reject("duplicate"))
        #expect(slot.fail(attempt, "late", at: 2) == .init())
        #expect(count.value == 1)
        #expect(slot.poll(at: 5).cancelsWake)
        #expect(slot.value == 23 && count.value == 1)
        slot.clearWaker()
        let latest = try #require(slot.reload(at: 6).startedAttempt)
        #expect(slot.completer(latest).reject("bad"))
        #expect(slot.poll(at: 7).changed && slot.error == .load("bad"))
        #expect(count.value == 1)
    }

    @Test func unloadingSlotDisarmsHeldCompleters() throws {
        let count = LazyWakeCount()
        func makeReply() throws -> LazyCompleter<Int, String> {
            let slot = Slot(waker: count.waker())
            let attempt = try #require(slot.load(at: 0).startedAttempt)
            let reply = slot.completer(attempt)
            #expect(reply.isCurrent)
            return reply
        }
        let reply = try makeReply()
        #expect(!reply.isCurrent && !reply.resolve(24))
        #expect(count.value == 0)
    }

    #if canImport(Dispatch) && !os(WASI)
    @Test func concurrentCompletersForTheSameAttemptHaveOneWinner() throws {
        let wakes = LazyWakeCount()
        let accepts = LazyWakeCount()
        let slot = Slot(waker: wakes.waker())
        let attempt = try #require(slot.load(at: 0).startedAttempt)
        let replies = (0..<32).map { _ in slot.completer(attempt) }
        DispatchQueue.concurrentPerform(iterations: replies.count) { i in
            if replies[i].resolve(i) { accepts.bump() }
        }
        #expect(wakes.value == 1 && accepts.value == 1)
        #expect(slot.poll(at: 50).changed)
        #expect(slot.isReady && wakes.value == 1)
    }
    #endif

    @Test func stateTransformationsAndFailureDescriptions() {
        let ready = LazyState<Int, String>.ready(5)
        #expect(ready.map { $0 * 2 }.asReady == 10)
        let failed = LazyState<Int, String>.failed("missing")
        #expect(failed.mapError { $0.count }.asFailed == 7)
        #expect(LazyError<String>.timedOut.description == "lazy load timed out")
        #expect(LazyError<Int>.timedOut.asLoad == nil)
        #expect(LazyError.load("missing").description == "missing")
    }
}
