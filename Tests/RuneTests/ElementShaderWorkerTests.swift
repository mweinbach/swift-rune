#if canImport(Dispatch) && !os(WASI)
import Dispatch
import Foundation
import Testing
@testable import Rune

@Suite("Element shader compilation")
struct ElementShaderWorkerTests {
    private typealias Worker = ElementShaderWorker<Int>
    private typealias Key = ElementShaderPipelineKey

    private final class Gate: Sendable {
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        func compile(_ result: Int) -> Int {
            started.signal()
            return release.wait(timeout: .now() + 10) == .success ? result : -1
        }
        func start(_ worker: Worker, key: Key) -> Bool {
            worker.enqueue(key, priority: .prewarm) { [self] _ in compile(1) }
            return started.wait(timeout: .now() + 10) == .success
        }
    }

    private let a = Key(contentHash: 1, format: 1)
    private let b = Key(contentHash: 2, format: 1)
    private let c = Key(contentHash: 3, format: 1)
    private let d = Key(contentHash: 1, format: 2)

    @Test func latePrewarmWatcherCanUnsubscribeWithoutCancellingVisibleDemand() throws {
        let worker = Worker(), gate = Gate()
        let subscriber = DispatchSemaphore(value: 0), visible = DispatchSemaphore(value: 0)
        let subscriberWake = Waker { subscriber.signal() }
        try #require(gate.start(worker, key: a))
        worker.setWatchedHashes([a.contentHash], wake: subscriberWake)
        gate.release.signal()
        try #require(subscriber.wait(timeout: .now() + 10) == .success)
        worker.waitAll()
        #expect(worker.drainCompleted().count == 1)
        try #require(gate.start(worker, key: a))
        #expect(worker.enqueue(a, priority: .demand, wake: Waker { visible.signal() }) { _ in -1 } == .pending)
        worker.setWatchedHashes([], wake: subscriberWake)
        gate.release.signal()
        try #require(visible.wait(timeout: .now() + 10) == .success)
        #expect(subscriber.wait(timeout: .now()) == .timedOut)
        #expect(worker.drainCompleted().count == 1)
        withExtendedLifetime(subscriberWake) {}
    }

    @Test func pendingAndInFlightRequestsCompileOnceAndWakeTheLatestWindow() throws {
        let worker = Worker(), gate = Gate()
        let stale = DispatchSemaphore(value: 0), active = DispatchSemaphore(value: 0)
        try #require(gate.start(worker, key: a))
        #expect(worker.hasLiveThread)
        #expect(worker.enqueue(a, priority: .demand, wake: Waker { stale.signal() }) { _ in -1 } == .pending)
        #expect(worker.enqueue(a, priority: .demand, wake: Waker { active.signal() }) { _ in -1 } == .pending)
        #expect(worker.enqueue(b, priority: .demand, wake: Waker { stale.signal() }) { _ in 2 } == .pending)
        #expect(worker.enqueue(b, priority: .demand, wake: Waker { active.signal() }) { _ in -1 } == .pending)
        gate.release.signal()
        worker.waitAll()
        #expect(worker.enqueue(a, priority: .demand) { _ in -1 } == .ready)
        #expect(stale.wait(timeout: .now()) == .timedOut)
        #expect(active.wait(timeout: .now()) == .success)
        #expect(active.wait(timeout: .now()) == .success)
        #expect(active.wait(timeout: .now()) == .timedOut)
        #expect(try worker.drainCompleted().map { try $0.outcome.get() } == [1, 2])
        #expect(worker.drainCompleted().isEmpty)
    }

    @Test func promotionOvertakesOtherPrewarmsButPreservesDemandOrder() throws {
        let worker = Worker(), gate = Gate(), signal = DispatchSemaphore(value: 0)
        try #require(gate.start(worker, key: a))
        worker.enqueue(b, priority: .prewarm) { _ in 2 }
        worker.enqueue(c, priority: .prewarm) { _ in 3 }
        worker.enqueue(d, priority: .demand) { _ in 4 }
        worker.enqueue(c, priority: .demand, wake: Waker { signal.signal() }) { _ in -1 }
        worker.enqueue(c, priority: .prewarm) { _ in -1 }
        gate.release.signal()
        worker.waitAll()
        let jobs = worker.drainCompleted()
        #expect(jobs.map(\.key) == [a, d, c, b])
        #expect(try jobs.map { try $0.outcome.get() } == [1, 4, 3, 2])
        #expect(signal.wait(timeout: .now()) == .success)
    }

    @Test func captureCanStealQueuedWorkButWaitsForAnActiveCompiler() throws {
        let worker = Worker(), gate = Gate()
        try #require(gate.start(worker, key: a))
        worker.enqueue(b, priority: .demand) { _ in 2 }
        #expect(worker.waitFor(b) == .compileLocally)
        #expect(worker.waitFor(b) == .notTracked)
        DispatchQueue.global().async { gate.release.signal() }
        #expect(worker.waitFor(a) == .settled)
        #expect(worker.waitFor(a) == .settled)
        #expect(try worker.drainCompleted().map { try $0.outcome.get() } == [1])
        #expect(worker.waitFor(a) == .notTracked)
    }

    @Test func reconfiguringSpecListKeepsDemandDropsPrewarmAndRearmsOnFormatChange() throws {
        let worker = Worker(), gate = Gate()
        try #require(gate.start(worker, key: a))
        worker.enqueue(b, priority: .prewarm) { _ in 2 }
        worker.enqueue(c, priority: .demand) { _ in 3 }
        let same = ShaderSpec("same")
        let different = ShaderSpec.withEntryPoint("same", "different")
        worker.setPrewarmSpecs([same, same, different])
        #expect(worker.prewarmSpecs == [same, different])
        #expect(worker.takePrewarmBatch(for: 1) == [same, different])
        worker.setPrewarmSpecs([same, different])
        #expect(worker.takePrewarmBatch(for: 1).isEmpty)
        #expect(worker.takePrewarmBatch(for: 2) == [same, different])
        gate.release.signal()
        worker.waitAll()
        #expect(worker.drainCompleted().map(\.key) == [a, c])
        worker.cancelPending()
        #expect(worker.takePrewarmBatch(for: 2) == [same, different])
        worker.setPrewarmSpecs((0 ..< 200).map { ShaderSpec(String($0)) })
        #expect(worker.prewarmSpecs.count == maxShaderPipelines)
        #expect(worker.prewarmSpecs.last == ShaderSpec(String(maxShaderPipelines - 1)))
    }

    @Test func compilerErrorSettlesWakesAndAllowsTheNextPipeline() throws {
        enum Invalid: Error { case shader }
        let worker = Worker(), signal = DispatchSemaphore(value: 0)
        worker.enqueue(a, priority: .demand, wake: Waker { signal.signal() }) { _ in throw Invalid.shader }
        worker.enqueue(b, priority: .demand) { _ in 2 }
        worker.waitAll()
        #expect(signal.wait(timeout: .now()) == .success)
        let jobs = worker.drainCompleted()
        try #require(jobs.count == 2)
        #expect(throws: Invalid.shader) { try jobs[0].outcome.get() }
        #expect(try jobs[1].outcome.get() == 2)
        worker.enqueue(c, priority: .demand) { _ in 3 }
        worker.waitAll()
        worker.cancelPending()
        #expect(worker.drainCompleted().isEmpty)
    }

    @Test func droppingTheWorkerCancelsQueuedAndJoinsTheActiveBuildWithoutWaking() throws {
        let started = DispatchSemaphore(value: 0), finished = DispatchSemaphore(value: 0)
        let unexpected = DispatchSemaphore(value: 0)
        var worker: Worker? = Worker()
        worker?.enqueue(a, priority: .demand, wake: Waker { unexpected.signal() }) { token in
            started.signal()
            let limit = ProcessInfo.processInfo.systemUptime + 10
            while !token.isCancelled, ProcessInfo.processInfo.systemUptime < limit {
                Thread.sleep(forTimeInterval: 0.0005)
            }
            if token.isCancelled { finished.signal() }
            return 1
        }
        worker?.enqueue(b, priority: .demand) { _ in unexpected.signal(); return 2 }
        try #require(started.wait(timeout: .now() + 10) == .success)
        worker = nil
        #expect(finished.wait(timeout: .now()) == .success)
        #expect(unexpected.wait(timeout: .now()) == .timedOut)
        let closed = Worker()
        closed.shutdownAndJoin()
        #expect(closed.enqueue(b, priority: .demand) { _ in 2 } == .spawnFailed)
    }
}
#endif
