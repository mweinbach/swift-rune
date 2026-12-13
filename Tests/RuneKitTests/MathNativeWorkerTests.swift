#if !os(WASI)
import Foundation
import Testing
import Rune
@testable import RuneKit

@Suite("Math worker hibernation", .serialized)
struct MathNativeWorkerTests {
    @Test func idlePolicyReleasesAnInstanceBeforeHibernation() {
        let policy = MathIdlePolicy()
        var state = MathIdleState.instanceWarm
        #expect(policy.instanceIdle == 2 && policy.workerIdle == 30)
        let release = state.step(.timeout, policy: policy)
        #expect(release == [.releaseInstance, .wait(28)])
        #expect(state == .moduleWarm)
        let renewed = state.step(.jobHandled, policy: policy)
        #expect(renewed == [.wait(2)])
        #expect(state == .instanceWarm)
        _ = state.step(.timeout, policy: policy)
        let timeout = state.step(.timeout, policy: policy)
        #expect(timeout == [.tryHibernate])
        #expect(state == .moduleWarm)
        let stopped = state.step(.hibernateCommitted, policy: policy)
        #expect(stopped.isEmpty && state == .stopped)
        let ignored = state.step(.jobHandled, policy: policy)
        #expect(ignored.isEmpty && state == .stopped)
    }

    @Test func earlyRestShortDeadlineAndDisconnectHaveSeparateEffects() {
        let policy = MathIdlePolicy(instanceIdle: 2, workerIdle: 1)
        var state = MathIdleState.instanceWarm
        let wait = state.step(.jobHandled, policy: policy)
        #expect(wait == [.wait(1)])
        let timeout = state.step(.timeout, policy: policy)
        #expect(timeout == [.tryHibernate] && state == .instanceWarm)
        let rest = state.step(.rest, policy: policy)
        #expect(rest == [.tryHibernate] && state == .instanceWarm)
        let dropped = state.step(.disconnected, policy: policy)
        #expect(dropped == [.dropAndExit] && state == .stopped)
    }

    @Test func sandboxChargesTheSharedProgramAndPrivateGuestSeparately() throws {
        let guest = try #require(MathSandbox())
        #expect(guest.moduleBytes > 100_000)
        #expect(guest.liveBytes == guest.moduleBytes)
        let bytes = try #require(guest.evalWire("x^2"))
        #expect(guest.liveBytes > guest.moduleBytes + WasmSandboxLimits.maxStackHeight)
        #expect(MathCacheLimits.gauge.bytes >= guest.liveBytes)
        let list = try #require(MathWire.decode(bytes))
        let a = try #require(MathRaster.rasterize(list, bodyPt: 15, ink: .white, scale: 2))
        #expect(MathRaster.fontStoreBytes > 200_000)
        #expect(MathCacheLimits.gauge.bytes >= guest.liveBytes + MathRaster.fontStoreBytes)
        guest.releaseInstance()
        #expect(guest.liveBytes == guest.moduleBytes)
        MathRaster.clearFontStore()
        #expect(MathRaster.fontStoreBytes == 0)
        let b = try #require(MathRaster.rasterize(list, bodyPt: 15, ink: .white, scale: 2))
        #expect(a.pixels.rgbaBytes() == b.pixels.rgbaBytes())
        #expect(guest.evalWire("x^2") == bytes)
        #expect(guest.instanceGeneration == 2)
        #expect(MathRaster.fontStoreBytes > 200_000)
    }

    private final class Completions: @unchecked Sendable {
        private let gate = NSCondition()
        private var blocked: Bool
        private var accepted: [String] = []
        private var received: [String] = []
        private var failed = 0

        init(blocked: Bool = false) { self.blocked = blocked }

        func send(_ next: Int, to worker: MathBackgroundWorker) -> Bool {
            let key = MathKey(src: "x+\(next)", bodyPt: 14, ink: .white, scale: 1)
            guard worker.enqueue(key: key, emPt: 14, ink: .white, scale: 1) else { return false }
            gate.lock()
            accepted.append(key.src)
            gate.unlock()
            return true
        }

        func finish(_ key: MathKey, _ result: MathRaster.Rasterized?) {
            gate.lock()
            received.append(key.src)
            if result == nil { failed += 1 }
            gate.broadcast()
            while blocked { gate.wait() }
            gate.unlock()
        }

        func release() {
            gate.lock()
            blocked = false
            gate.broadcast()
            gate.unlock()
        }

        func waitForAll() -> Bool {
            gate.lock()
            defer { gate.unlock() }
            let limit = Date(timeIntervalSinceNow: 30)
            while received.count < accepted.count {
                if !gate.wait(until: limit) { break }
            }
            return received == accepted && failed == 0
        }
    }

    private func waitFor(_ condition: () -> Bool) -> Bool {
        let limit = Date(timeIntervalSinceNow: 10)
        while !condition() && limit.timeIntervalSinceNow > 0 { Thread.sleep(forTimeInterval: 0.01) }
        return condition()
    }

    @Test func idleDropsGuestThenExitsAndRespawnsOnDemand() throws {
        let out = Completions()
        let worker = MathBackgroundWorker(policy: .init(instanceIdle: 0.20, workerIdle: 0.8), finished: out.finish)
        defer { worker.requestRest() }
        #expect(worker.snapshot.phase == .stopped)
        #expect(out.send(1, to: worker))
        try #require(out.waitForAll())
        let first = worker.snapshot
        #expect(first.phase == .instanceWarm && first.bytes > 500_000)
        #expect(first.generation == 1)
        #expect(waitFor { worker.snapshot.phase == .moduleWarm && worker.snapshot.bytes < first.bytes })
        #expect(out.send(2, to: worker))
        try #require(out.waitForAll())
        #expect(worker.snapshot.generation == first.generation)
        #expect(waitFor { worker.snapshot.phase == .stopped && worker.snapshot.bytes == 0 })
        #expect(out.send(3, to: worker))
        try #require(out.waitForAll())
        #expect(worker.snapshot.generation == first.generation + 1)
        worker.requestRest()
        #expect(waitFor { worker.snapshot.phase == .stopped && worker.snapshot.bytes == 0 })
    }

    @Test func hibernationRacingNewEnqueuesDoesNotLoseWork() throws {
        let out = Completions()
        let worker = MathBackgroundWorker(policy: .init(instanceIdle: 0.01, workerIdle: 0.05), finished: out.finish)
        defer { worker.requestRest() }
        for i in 0..<40 {
            #expect(out.send(i, to: worker))
            if i.isMultiple(of: 3) { worker.requestRest() }
        }
        worker.requestRest()
        #expect(out.waitForAll())
        #expect(waitFor { worker.snapshot.phase == .stopped && worker.snapshot.bytes == 0 })
    }

    @Test func fullQueueRetainsPendingRestAndDrainsEveryAcceptedJob() throws {
        let out = Completions(blocked: true)
        let worker = MathBackgroundWorker(policy: .init(instanceIdle: 45, workerIdle: 60), finished: out.finish)
        defer { out.release(); worker.requestRest() }
        #expect(out.send(0, to: worker))
        try #require(out.waitForAll())
        for i in 1...WasmSandboxLimits.maxQueuedJobs { #expect(out.send(i, to: worker)) }
        #expect(worker.snapshot.queued == WasmSandboxLimits.maxQueuedJobs)
        worker.requestRest()
        #expect(!out.send(9001, to: worker))
        #expect(worker.snapshot.restRequested)
        out.release()
        #expect(out.waitForAll())
        #expect(waitFor { worker.snapshot.phase == .stopped && worker.snapshot.bytes == 0 })
    }
}
#endif
