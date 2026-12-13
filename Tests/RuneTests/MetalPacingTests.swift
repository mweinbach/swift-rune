#if !os(WASI)
import Foundation
import Testing
@testable import Rune

private final class PaceProbe: @unchecked Sendable {
    let lock = NSCondition()
    private var values: [UInt64] = []
    private var ticket: UInt64 = 0

    var current: UInt64 { lock.withLock { ticket } }
    var recorded: [UInt64] { lock.withLock { values } }
    func set(_ value: UInt64) { lock.withLock { ticket = value } }
    func append(_ value: UInt64) {
        lock.withLock {
            values.append(value)
            lock.broadcast()
        }
    }
    func wait(until count: Int) -> [UInt64] {
        let deadline = Date(timeIntervalSinceNow: 3)
        return lock.withLock {
            while values.count < count {
                if !lock.wait(until: deadline) { break }
            }
            return values
        }
    }
}

@Suite("Metal surface pacing and ordered retirement")
struct MetalPacingTests {
    @Test func capsArePerSurfaceAndWaitForTheRetiredPrefix() {
        let queue = MetalCommandRetirementQueue()
        let upload = queue.submit()
        let a = queue.submit(surfaceID: 7)
        let b = queue.submit(surfaceID: 8)
        #expect(queue.tryPace() == a)
        #expect(queue.tryPace(surfaceID: 7) == nil)
        #expect(queue.tryPace(surfaceID: 8, maxInFlight: 0) == b)
        let c = queue.submit(surfaceID: 7)
        #expect(queue.tryPace(surfaceID: 7) == a)
        queue.markCompleted(a)
        queue.markCompleted(b)
        #expect(queue.tryPace(surfaceID: 7) == a)
        #expect(queue.oldestInFlight(surfaceID: 8) == b)
        queue.markCompleted(upload)
        #expect(queue.tryPace(surfaceID: 7) == nil)
        #expect(queue.oldestInFlight(surfaceID: 8) == nil)
        #expect(queue.oldestInFlight(surfaceID: 7) == c)
        queue.markCompleted(c)
        queue.pace(surfaceID: 7)
        #expect(queue.isEmpty)
    }

    @Test func replacementKeepsEarliestTargetAndCapturesTicketAtArm() {
        let queue = MetalCommandRetirementQueue()
        let probe = PaceProbe()
        let first = queue.submit(surfaceID: 4)
        let second = queue.submit(surfaceID: 4)
        let wake = GpuPaceWake(ticket: { probe.current }, wake: probe.append)
        probe.set(10)
        queue.armPaceWake(surfaceID: 4, target: first, wake: wake)
        probe.set(11)
        queue.armPaceWake(surfaceID: 4, target: second, wake: wake)
        probe.set(12)
        queue.armPaceWake(surfaceID: 4, target: second, wake: nil)
        queue.markCompleted(first)
        #expect(probe.wait(until: 1) == [11])
        queue.armPaceWake(surfaceID: 4, target: second, wake: wake)
        probe.set(13)
        queue.armPaceWake(surfaceID: 5, target: second, wake: GpuPaceWake { probe.append(99) })
        queue.cancelPaceWake(surfaceID: 5)
        queue.markCompleted(second)
        #expect(probe.wait(until: 2) == [11, 12])
        queue.armPaceWake(surfaceID: 6, target: second, wake: GpuPaceWake {
            queue.cancelPaceWake(surfaceID: 6)
            probe.append(14)
        })
        #expect(probe.wait(until: 3) == [11, 12, 14])
    }

    @Test func idleExitCanRearmAndCloseDropsWaiters() {
        let waiter = GpuPaceWaiter(idleInterval: 0.01)
        let probe = PaceProbe()
        waiter.arm(surfaceID: 0, target: 1, wake: GpuPaceWake { probe.append(1) }, reap: { 1 })
        #expect(probe.wait(until: 1) == [1])
        let deadline = Date(timeIntervalSinceNow: 2)
        while waiter.active && deadline.timeIntervalSinceNow > 0 {
            Thread.sleep(forTimeInterval: 0.002)
        }
        #expect(!waiter.active)
        waiter.arm(surfaceID: 0, target: 3, wake: GpuPaceWake { probe.append(3) }, reap: { 2 })
        waiter.arm(surfaceID: 1, target: 2, wake: GpuPaceWake { probe.append(2) }, reap: { 2 })
        #expect(probe.wait(until: 2) == [1, 2])
        waiter.close()
        waiter.arm(surfaceID: 0, target: 3, wake: GpuPaceWake { probe.append(4) }, reap: { 3 })
        #expect(!waiter.active)
        #expect(probe.recorded == [1, 2])
    }

    @Test func deviceLossReleasesFramesAndFailsMaps() {
        let queue = MetalCommandRetirementQueue()
        let probe = PaceProbe()
        let first = queue.submit(surfaceID: 7)
        let second = queue.submit(surfaceID: 7)
        queue.armPaceWake(surfaceID: 7, target: second, wake: GpuPaceWake { probe.append(4) })
        queue.mapAfterWork { probe.append($0 ? 8 : 5) }
        queue.markCompleted(first, error: "GPU reset")
        #expect(probe.wait(until: 1) == [4])
        #expect(queue.lostReason == "GPU reset")
        #expect(queue.oldestInFlight(surfaceID: 7) == nil)
        queue.onSubmittedWorkDone { probe.append(6) }
        #expect(probe.recorded == [4, 5, 6])
        queue.markCompleted(second, error: "another failure")
        queue.poll()
        #expect(queue.lostReason == "GPU reset")
        #expect(queue.isEmpty)
    }

    @Test func waitsHaveCheckedSerialBoundsAndNonReentrantCallbacks() throws {
        let queue = MetalCommandRetirementQueue()
        let probe = PaceProbe()
        let a = queue.submit()
        queue.onSubmittedWorkDone {
            probe.append(1)
            queue.poll()
            probe.append(2)
        }
        queue.mapAfterWork { probe.append($0 ? 3 : 4) }
        let b = queue.submit()
        #expect(throws: MetalCommandRetirementQueue.WaitError.wrongSubmissionIndex(requested: b + 1, last: b)) {
            try queue.wait(for: b + 1, timeout: 0)
        }
        #expect(throws: MetalCommandRetirementQueue.WaitError.timeout) {
            try queue.wait(for: a, timeout: 0)
        }
        queue.markCompleted(a)
        #expect(try queue.wait(for: a, timeout: 0) == .waitSucceeded)
        #expect(probe.recorded == [1, 2, 3])
        Thread.detachNewThread { queue.markCompleted(b) }
        #expect(try queue.wait(timeout: 2) == .queueEmpty)
    }

    @Test func idleWritesAvoidOpenAndExternallyBlockedWork() {
        let queue = MetalCommandRetirementQueue()
        let resource = MetalResourceUseCounter()
        resource.increment()
        #expect(!queue.waitTextureIdle(resource))
        resource.decrement()
        let blocked = queue.recordSubmission(externalWait: true)
        let copy = queue.recordSubmission(keep: [resource])
        #expect(!queue.waitTextureIdle(resource))
        queue.markCompleted(blocked)
        let probe = PaceProbe()
        queue.onSubmittedWorkDone { probe.append(1) }
        Thread.detachNewThread { queue.markCompleted(copy) }
        #expect(queue.waitTextureIdle(resource))
        #expect(probe.recorded == [])
        queue.poll()
        #expect(probe.recorded == [1])
    }

    @Test func repeatedUsesAndObjectsCoalesceThenResetAfterTransferAndClear() {
        let resource = MetalResourceUseCounter()
        let first = MetalSubmissionKeep(), second = MetalSubmissionKeep()
        let ring = (0..<7).map { _ in MetalResourceUseCounter() }
        for _ in 0..<32 {
            first.append(resource)
            first.use(resource)
            for item in ring { first.append(item); first.use(item) }
        }
        #expect(first.objectCount == 8 && first.counterCount == 8)
        #expect(resource.activeCount == 1)
        second.append(contentsOf: first)
        #expect(second.objectCount == 8 && second.counterCount == 8)
        #expect(first.objectCount == 0 && first.counterCount == 0)
        first.append(resource)
        first.use(resource)
        #expect(resource.activeCount == 2)
        first.clearForReuse()
        #expect(resource.activeCount == 1)
        second.clearForReuse()
        #expect(resource.activeCount == 0)
        #expect(ring.allSatisfy { $0.activeCount == 0 })
        func loseKeep() {
            let keep = MetalSubmissionKeep()
            keep.use(resource)
            keep.use(resource)
            #expect(resource.activeCount == 1)
        }
        loseKeep()
        #expect(resource.activeCount == 0)
    }

    @Test func zeroingWaitsForSubmittedCommandsOnlyAndRefusesExternalDependencies() {
        let queue = MetalCommandRetirementQueue()
        let resource = MetalResourceUseCounter()
        resource.increment()
        defer { resource.decrement() }
        #expect(queue.waitForCommittedUses(resource))
        let first = queue.recordSubmission(externalWait: true)
        let second = queue.recordSubmission(keep: [resource])
        #expect(!queue.waitForCommittedUses(resource))
        queue.markCompleted(first)
        Thread.detachNewThread { queue.markCompleted(second) }
        #expect(queue.waitForCommittedUses(resource))
        #expect(!queue.waitTextureIdle(resource))
    }

    @Test func armedWakeReportsCapturedTicketWithoutRunningItsCallback() {
        let probe = PaceProbe()
        probe.set(92)
        let armed = GpuPaceWake(ticket: { probe.current }, wake: probe.append).arm()
        probe.set(99)
        #expect(String(reflecting: armed) == "ArmedPaceWake.ticketed(ticket: 92)")
        #expect(String(reflecting: GpuPaceWake({}).arm()) == "ArmedPaceWake.plain")
        #expect(probe.recorded.isEmpty)
        armed()
        #expect(probe.recorded == [92])
    }

    @Test func keepPoolCapsAndShrinksOnlyAfterSmallUses() {
        let queue = MetalCommandRetirementQueue()
        let resource = MetalResourceUseCounter()
        for _ in 0..<32 { queue.submit(keep: [resource]) }
        #expect(resource.activeCount == 32)
        queue.markAllCompleted()
        queue.reap()
        #expect(queue.pooledKeepCount == 8)
        #expect(resource.activeCount == 0)
        let keep = MetalSubmissionKeep()
        for _ in 0..<600 { keep.use(MetalResourceUseCounter()) }
        #expect(keep.counterCount == 600)
        let burst = keep.capacity
        keep.clearForReuse()
        for _ in 0..<3 {
            keep.use(resource)
            keep.clearForReuse()
            #expect(keep.capacity == burst)
        }
        keep.use(resource)
        keep.clearForReuse()
        #expect(keep.capacity < burst)
        for _ in 0..<4_096 { keep.use(MetalResourceUseCounter()) }
        #expect(keep.counterCount == 4_096)
        keep.clearForReuse()
        keep.clearForReuse()
        #expect(keep.capacity < 512)
        #expect(resource.activeCount == 0)
    }
}
#endif
