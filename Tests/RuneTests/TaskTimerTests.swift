#if !os(WASI)
import Foundation
import Testing
@testable import Rune

@Suite("Native task scheduling", .serialized)
struct TaskTimerTests {
    private func pool(keep: Int = 0, linger: Double = 0.04, hibernate: Double? = nil) -> RuneTaskPool {
        RuneTaskPool(keep: keep, linger: linger, tidyIdle: 0.02, tidyMinGap: 0.03,
                     tidy: .custom(nil), hibernateAfter: hibernate)
    }

    private func waitUntil(_ test: () -> Bool) -> Bool {
        let timeout = Date().addingTimeInterval(5)
        while !test() && Date() < timeout { Thread.sleep(forTimeInterval: 0.001) }
        return test()
    }

    @Test func timerAndWorkerActions() {
        #expect(RuneTaskTimers.nextAction(due: 1, now: 1, lingerDue: 0) == .dispatch)
        #expect(RuneTaskTimers.nextAction(due: 2, now: 1, lingerDue: 0) == .wait(1))
        #expect(RuneTaskTimers.nextAction(due: nil, now: 1, lingerDue: 3) == .wait(2))
        #expect(RuneTaskTimers.nextAction(due: nil, now: 3, lingerDue: 3) == .stop)
        #expect(RuneTaskPool.nextWorkerAction(now: 10, exitDue: nil, tidyWait: nil) == .wait(nil))
        #expect(RuneTaskPool.nextWorkerAction(now: 10, exitDue: 10, tidyWait: 0) == .exit)
        #expect(RuneTaskPool.nextWorkerAction(now: 10, exitDue: nil, tidyWait: 0) == .tidy)
        #expect(RuneTaskPool.nextWorkerAction(now: 10, exitDue: 11, tidyWait: 3) == .wait(1))
        #expect(RuneTaskPool.nextWorkerAction(now: 10, exitDue: 15, tidyWait: 3) == .wait(3))
        #expect(RuneTaskPool.keepIdleExit == 60)
    }

    @Test func heapOrdersEqualDeadlinesBySubmission() {
        let timers = RuneTaskTimers()
        var expected: [RuneTaskTimers.Entry] = []
        for i in 0..<1024 {
            let item = RuneTaskTimers.Entry(due: Double(i * 37 % 71), sequence: UInt64(i),
                                            name: "task", work: {})
            expected.append(item)
            timers.insert(item)
        }
        expected.sort { $0.due == $1.due ? $0.sequence < $1.sequence : $0.due < $1.due }
        let actual = expected.map { _ in timers.popFirst().sequence }
        #expect(actual == expected.map(\.sequence))
        #expect(timers.count == 0)
    }

    @Test func delayedWorkUsesOneLazyTimerAndDoesNotParkWorkers() throws {
        let p = pool()
        let ready = DispatchSemaphore(value: 0), later = DispatchSemaphore(value: 0)
        #expect(!p.timerRunning)
        for _ in 0..<8 {
            try p.runAfter(name: "later", delaySeconds: 0.35) { later.signal() }
        }
        #expect(p.timerRunning)
        #expect(p.threads == 0)
        #expect(p.pendingTimerCount == 8)
        try p.runAfter(name: "earlier", delaySeconds: 0.005) { ready.signal() }
        #expect(ready.wait(timeout: .now() + 5) == .success)
        #expect(later.wait(timeout: .now()) == .timedOut)
        for _ in 0..<8 { #expect(later.wait(timeout: .now() + 5) == .success) }
        #expect(waitUntil { !p.timerRunning && p.threads == 0 })
        try p.runAfter(name: "respawn timer", delaySeconds: 0.001) { ready.signal() }
        #expect(ready.wait(timeout: .now() + 5) == .success)
        #expect(waitUntil { !p.timerRunning })
    }

    @Test func zeroDelayBypassesTimerAndInvalidDelaysFailSynchronously() throws {
        let p = pool()
        let ready = DispatchSemaphore(value: 0)
        for delay in [Double.infinity, Double.nan, -0.001, Double.greatestFiniteMagnitude] {
            #expect(throws: RuneTaskPool.TimerError.invalidDelay) {
                try p.runAfter(name: "bad", delaySeconds: delay) { ready.signal() }
            }
        }
        #expect(ready.wait(timeout: .now()) == .timedOut)
        try p.runAfter(name: "now", delaySeconds: 0) { ready.signal() }
        #expect(ready.wait(timeout: .now() + 5) == .success)
        #expect(!p.timerRunning)
    }

    @Test func hibernationIgnoresSpuriousWakesAndRespawnsOnDemand() throws {
        let p = pool(keep: 2, linger: 0.01, hibernate: 0.05)
        let ready = DispatchSemaphore(value: 0)
        for _ in 0..<3 {
            try p.run(name: "wake") { ready.signal() }
            #expect(ready.wait(timeout: .now() + 5) == .success)
            #expect(waitUntil {
                p.wakeAll()
                return p.threads == 0
            })
        }
    }

    @Test func explicitFloorDisablesHibernationEvenAtDefaultCount() throws {
        for n in [1, RuneTaskPool.defaultKeep] {
            let p = pool(keep: RuneTaskPool.defaultKeep, linger: 0.01, hibernate: 0.03)
            defer { p.setKeep(0) }
            let ready = DispatchSemaphore(value: 0)
            try p.run(name: "keep") { ready.signal() }
            #expect(ready.wait(timeout: .now() + 5) == .success)
            p.setKeep(n)
            Thread.sleep(forTimeInterval: 0.1)
            #expect(p.threads == 1)
            p.setKeep(0)
            #expect(waitUntil { p.threads == 0 })
        }
    }

    private final class OnDrop: Sendable {
        let done: DispatchSemaphore
        init(_ done: DispatchSemaphore) { self.done = done }
        deinit { done.signal() }
    }

    @Test func idleWorkerDoesNotRetainFinishedJob() throws {
        let p = pool(keep: 1)
        defer { p.setKeep(0) }
        let released = DispatchSemaphore(value: 0)
        try p.run(name: "drop") { [token = OnDrop(released)] in withExtendedLifetime(token) {} }
        #expect(released.wait(timeout: .now() + 5) == .success)
        #expect(p.threads == 1)
    }

    @Test func swiftTaskHandlesStillCompleteAndCancel() async {
        let ready = DispatchSemaphore(value: 0), released = DispatchSemaphore(value: 0)
        let first = RuneTask.spawn(name: "call") { ready.signal() }
        await first.value
        #expect(ready.wait(timeout: .now()) == .success)
        let delayed = RuneTask.spawnAfter(name: "delay", delaySeconds: 0.005) { ready.signal() }
        await delayed.value
        #expect(ready.wait(timeout: .now()) == .success)
        let cancelled = RuneTask.spawnAfter(name: "cancel", delaySeconds: 1) { [token = OnDrop(released)] in
            _ = withExtendedLifetime(token) { ready.signal() }
        }
        cancelled.cancel()
        await cancelled.value
        #expect(released.wait(timeout: .now() + 5) == .success)
        #expect(ready.wait(timeout: .now()) == .timedOut)
    }
}
#endif
