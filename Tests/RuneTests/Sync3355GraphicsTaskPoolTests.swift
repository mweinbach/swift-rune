import Foundation
import XCTest
@testable import Rune

/// Upstream a063e1d42 `rune-core/src/task/pool_tests.rs` and `app/tests.rs`
/// (`task_pool_keep_threads_defaults_to_two_and_updates_pool`).
final class Sync3355GraphicsTaskPoolTests: XCTestCase {
    private final class Barrier: @unchecked Sendable {
        private let cond = NSCondition()
        private let parties: Int
        private var arrived = 0
        private var generation = 0
        init(_ parties: Int) { self.parties = parties }
        func wait() {
            cond.lock()
            defer { cond.unlock() }
            let gen = generation
            arrived += 1
            if arrived == parties {
                arrived = 0
                generation += 1
                cond.broadcast()
                return
            }
            while gen == generation { cond.wait() }
        }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        private let signal = DispatchSemaphore(value: 0)
        func bump() {
            lock.withLock { value += 1 }
            signal.signal()
        }
        var count: Int { lock.withLock { value } }
        func waitSignal(_ seconds: Double = 2.0) -> Bool {
            signal.wait(timeout: .now() + seconds) == .success
        }
    }

    private func testPool(keep: Int, linger: Double, tidyIdle: Double = RuneTask.idleTimeout,
                          tidyMinGap: Double = RuneTask.idleMinGap,
                          tidy: (@Sendable () -> Void)? = nil) -> RuneTaskPool {
        RuneTaskPool(keep: keep, linger: linger, tidyIdle: tidyIdle, tidyMinGap: tidyMinGap, tidy: .custom(tidy))
    }

    private func waitUntil(_ timeout: Double = 2.0, _ pred: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !pred() {
            if Date() >= deadline { return false }
            Thread.sleep(forTimeInterval: 0.005)
        }
        return true
    }

    private func runAndWait(_ pool: RuneTaskPool, _ name: String) throws {
        let done = DispatchSemaphore(value: 0)
        try pool.run(name: name) { done.signal() }
        XCTAssertEqual(done.wait(timeout: .now() + 2.0), .success)
    }

    /// `zero_kept_workers_drains_and_accepts_more_work`
    func testZeroKeptWorkersDrainsAndAcceptsMoreWork() throws {
        let pool = testPool(keep: 0, linger: 0.04)
        let start = Barrier(3)
        let release = Barrier(3)
        let done = Counter()
        for i in 0..<2 {
            try pool.run(name: "burst-1-\(i)") {
                start.wait()
                release.wait()
                done.bump()
            }
        }
        start.wait()
        XCTAssertEqual(pool.threads, 2)
        release.wait()
        XCTAssertTrue(waitUntil { done.count == 2 })
        XCTAssertTrue(waitUntil { pool.threads == 0 }, "expected zero-keep pool to drain, got \(pool.threads)")
        try runAndWait(pool, "after-drain")
        XCTAssertTrue(waitUntil { pool.threads == 0 }, "expected pool to drain again, got \(pool.threads)")
    }

    /// `retiring_worker_runs_tidy_with_one_kept_worker`
    func testRetiringWorkerRunsTidyWithOneKeptWorker() throws {
        let tidies = Counter()
        // tidy_idle 10s >> 40ms linger: the tidy is NOT due by timer when retiring.
        let pool = testPool(keep: 1, linger: 0.04, tidyIdle: 10.0, tidyMinGap: 180.0, tidy: { tidies.bump() })
        let start = Barrier(3)
        let release = Barrier(3)
        for i in 0..<2 {
            try pool.run(name: "work-\(i)") {
                start.wait()
                release.wait()
            }
        }
        start.wait()
        XCTAssertEqual(pool.threads, 2)
        release.wait()
        XCTAssertTrue(tidies.waitSignal(), "retiring overflow worker should run tidy")
        XCTAssertTrue(waitUntil { pool.threads == 1 })
        XCTAssertEqual(tidies.count, 1)
        Thread.sleep(forTimeInterval: 0.08)
        XCTAssertEqual(pool.threads, 1)
        XCTAssertEqual(tidies.count, 1)
        pool.setKeep(0)
        XCTAssertTrue(tidies.waitSignal(), "retiring kept worker should run tidy")
        XCTAssertTrue(waitUntil { pool.threads == 0 })
        XCTAssertEqual(tidies.count, 2)
    }

    /// `retiring_worker_runs_tidy_with_zero_kept_workers`
    func testRetiringWorkerRunsTidyWithZeroKeptWorkers() throws {
        let tidies = Counter()
        let pool = testPool(keep: 0, linger: 0.04, tidyIdle: 10.0, tidyMinGap: 180.0, tidy: { tidies.bump() })
        try runAndWait(pool, "solo")
        XCTAssertTrue(tidies.waitSignal(), "retiring worker should run tidy")
        XCTAssertTrue(waitUntil { pool.threads == 0 })
        XCTAssertEqual(tidies.count, 1)
    }

    /// `scale_up_under_load_and_scale_down_to_configured_floor`
    func testScaleUpUnderLoadAndScaleDownToConfiguredFloor() throws {
        let pool = testPool(keep: 2, linger: 0.04)
        let start = Barrier(5)
        let release = Barrier(5)
        for i in 0..<4 {
            try pool.run(name: "load-\(i)") {
                start.wait()
                release.wait()
            }
        }
        start.wait()
        XCTAssertEqual(pool.threads, 4)
        release.wait()
        XCTAssertTrue(waitUntil { pool.threads == 2 }, "expected floor 2, got \(pool.threads)")
        Thread.sleep(forTimeInterval: 0.08)
        XCTAssertEqual(pool.threads, 2)
        pool.setKeep(0)
        XCTAssertTrue(waitUntil { pool.threads == 0 })
    }

    /// `linger_counts_from_last_task_not_last_wake`
    func testLingerCountsFromLastTaskNotLastWake() throws {
        let pool = testPool(keep: 0, linger: 0.12)
        try runAndWait(pool, "once")
        let deadline = Date().addingTimeInterval(2.0)
        var step = 0
        while pool.threads > 0 {
            XCTAssertLessThan(Date(), deadline, "worker never retired; wakes must not restart linger")
            if Date() >= deadline { break }
            if step % 2 == 0 {
                pool.wakeAll()
            } else {
                pool.setKeep(1)
                pool.setKeep(0)
            }
            step += 1
            Thread.sleep(forTimeInterval: 0.025)
        }
        XCTAssertEqual(pool.threads, 0)
    }

    /// `retiring_worker_skips_tidy_if_already_tidied_and_tidies_before_min_gap_after_new_work`
    func testRetiringWorkerSkipsTidyIfAlreadyTidiedAndTidiesBeforeMinGapAfterNewWork() throws {
        let tidies = Counter()
        let pool = testPool(keep: 1, linger: 0.06, tidyIdle: 0.02, tidyMinGap: 60.0, tidy: { tidies.bump() })
        // Part A: idle tidy fires while kept; retiring later must not tidy again.
        try runAndWait(pool, "job-a")
        XCTAssertTrue(tidies.waitSignal(), "idle tidy should run while kept")
        XCTAssertEqual(tidies.count, 1)
        Thread.sleep(forTimeInterval: 0.08)
        pool.setKeep(0)
        XCTAssertTrue(waitUntil { pool.threads == 0 })
        XCTAssertEqual(tidies.count, 1)

        // Part B: job 1 -> idle tidy -> job 2 (min gap suppresses the timer) -> retire tidies anyway.
        pool.setKeep(1)
        try runAndWait(pool, "job-b1")
        XCTAssertTrue(tidies.waitSignal(), "idle tidy after job-b1")
        XCTAssertEqual(tidies.count, 2)
        try runAndWait(pool, "job-b2")
        pool.setKeep(0)
        XCTAssertTrue(tidies.waitSignal(), "retiring worker must tidy despite min_gap")
        XCTAssertTrue(waitUntil { pool.threads == 0 })
        XCTAssertEqual(tidies.count, 3)
    }

    /// `tidy_state_machine_transitions`
    func testTidyStateMachineTransitions() {
        let t0 = 1_000.0
        var tidy = RuneWorkerTidy()
        XCTAssertNil(tidy.wait(now: t0, hasHook: true))
        XCTAssertFalse(tidy.takeDue(now: t0, hasHook: true))
        XCTAssertFalse(tidy.takeOnExit(hasHook: true))

        let idle = 10.0
        let minGap = 180.0
        tidy = tidy.onWork(now: t0, idle: idle, minGap: minGap)
        XCTAssertNil(tidy.wait(now: t0, hasHook: false))
        XCTAssertFalse(tidy.takeOnExit(hasHook: false))
        XCTAssertEqual(tidy.wait(now: t0, hasHook: true), idle)
        XCTAssertFalse(tidy.takeDue(now: t0 + 9.0, hasHook: true))

        let t1 = t0 + idle
        XCTAssertTrue(tidy.takeDue(now: t1, hasHook: true))
        XCTAssertNil(tidy.wait(now: t1, hasHook: true))
        XCTAssertFalse(tidy.takeOnExit(hasHook: true))

        let t2 = t1 + 5.0
        tidy = tidy.onWork(now: t2, idle: idle, minGap: minGap)
        XCTAssertEqual(tidy.wait(now: t2, hasHook: true), minGap - 5.0)
        XCTAssertFalse(tidy.takeDue(now: t2 + idle, hasHook: true))
        XCTAssertTrue(tidy.takeOnExit(hasHook: true))
        XCTAssertFalse(tidy.takeOnExit(hasHook: true))
    }

    /// `task_pool_keep_threads_defaults_to_two_and_updates_pool` (the `RuneTask` half; the
    /// `App.taskPoolKeepThreads` builder forwards to `RuneTask.setKeepThreads`).
    func testKeepThreadsDefaultsToTwoAndUpdatesPool() {
        let initial = RuneTask.keepThreads
        defer { RuneTask.setKeepThreads(initial) }
        XCTAssertEqual(initial, RuneTaskPool.defaultKeep)
        XCTAssertEqual(initial, 2)
        RuneTask.setKeepThreads(0)
        XCTAssertEqual(RuneTask.keepThreads, 0)
        RuneTask.setKeepThreads(4)
        XCTAssertEqual(RuneTask.keepThreads, 4)
    }

    /// The shared pool runs pooled spawns.
    func testSpawnPooledRunsWork() throws {
        let done = DispatchSemaphore(value: 0)
        try RuneTask.spawnPooled(name: "pooled") { done.signal() }
        XCTAssertEqual(done.wait(timeout: .now() + 2.0), .success)
    }
}
