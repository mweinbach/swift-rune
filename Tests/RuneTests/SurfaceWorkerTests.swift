#if canImport(Dispatch) && !os(WASI)
import Dispatch
import Foundation
import Testing
@testable import Rune

@Suite("Surface completion and read workers")
struct SurfaceWorkerTests {
    private final class Owner<Worker: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var worker: Worker?

        func put(_ value: Worker) { lock.withLock { worker = value } }
        func take() -> Worker? {
            lock.withLock {
                defer { worker = nil }
                return worker
            }
        }
    }
    private final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var numbers: [Int] = []
        let started = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let closed = DispatchSemaphore(value: 0)

        var seen: [Int] { lock.withLock { numbers } }
        @discardableResult func record(_ i: Int) -> Int {
            lock.withLock {
                numbers.append(i)
                return numbers.count
            }
        }
    }
    private final class Device: Sendable {
        let events: Events
        init(_ events: Events) { self.events = events }
        deinit { events.closed.signal() }
    }
    private enum Failure: Error { case lost }

    @Test func busyCompletionPollsBackOffAndNewSubmissionsResetTheDelay() {
        var policy = SurfacePollBackoff()
        let sequence = (0..<7).map { _ in policy.nextMilliseconds() }
        #expect(sequence == [1, 4, 8, 8, 8, 8, 8])
        policy.reset()
        #expect(policy.nextMilliseconds() == 1)
        #expect(policy.nextMilliseconds() == 4)

        let events = Events()
        let worker = SurfaceCompletionWorker {
            switch events.record(1) {
            case 1...3: return .pollAgain
            case 4:
                events.started.signal()
                _ = events.resume.wait(timeout: .now() + 3)
                return .pollAgain
            default:
                events.finished.signal()
                return .queueEmpty
            }
        }
        worker.wake()
        #expect(events.started.wait(timeout: .now() + 3) == .success)
        for _ in 0..<32 { worker.wake() }
        events.resume.signal()
        #expect(events.finished.wait(timeout: .now() + 3) == .success)
        worker.stop()
        #expect(events.seen.count == 5)
        #expect(worker.wakeHandle.isStopped)
    }

    @Test func activePollReceivesOneFollowUpAndStopsOnDeviceLoss() {
        let events = Events()
        let worker = SurfaceCompletionWorker { [device = Device(events)] in
            let events = device.events
            if events.record(1) == 1 {
                events.started.signal()
                _ = events.resume.wait(timeout: .now() + 3)
                return .queueEmpty
            }
            return .deviceLost
        }
        let wake = worker.wakeHandle
        worker.wake()
        #expect(events.started.wait(timeout: .now() + 3) == .success)
        for _ in 0..<100 { wake.wake() }
        events.resume.signal()
        #expect(wake.waitStopped(timeoutSeconds: 3))
        #expect(events.closed.wait(timeout: .now()) == .success)
        #expect(events.seen == [1, 1])
        worker.stop()
        worker.stop()
        wake.wake()
        #expect(wake.isStopped)
    }

    @Test func everyStopWaitsForInFlightPoll() {
        let events = Events()
        let worker = SurfaceCompletionWorker {
            events.record(1)
            events.started.signal()
            _ = events.resume.wait(timeout: .now() + 3)
            return .pollAgain
        }
        worker.wake()
        #expect(events.started.wait(timeout: .now() + 3) == .success)
        for _ in 0..<2 {
            DispatchQueue.global().async {
                worker.stop()
                events.finished.signal()
            }
        }
        #expect(events.finished.wait(timeout: .now() + 0.03) == .timedOut)
        events.resume.signal()
        for _ in 0..<2 { #expect(events.finished.wait(timeout: .now() + 3) == .success) }
        #expect(events.seen == [1])
    }

    @Test func pollCanDropItsOwnWorkerWithoutJoiningItself() {
        let events = Events()
        let owner = Owner<SurfaceCompletionWorker>()
        func start() -> SurfaceCompletionWake {
            let worker = SurfaceCompletionWorker {
                _ = owner.take()
                events.finished.signal()
                return .pollAgain
            }
            owner.put(worker)
            return worker.wakeHandle
        }
        let wake = start()
        wake.wake()
        #expect(events.finished.wait(timeout: .now() + 3) == .success)
        #expect(wake.waitStopped(timeoutSeconds: 3))
    }

    @Test func readWorkerStopsAfterActiveWaitAndSkipsQueuedItems() {
        let events = Events()
        let worker = SurfaceReadWorker<Int> { [device = Device(events)] item in
            let events = device.events
            events.record(item)
            events.started.signal()
            _ = events.resume.wait(timeout: .now() + 3)
            return true
        }
        #expect(worker.send(1))
        #expect(events.started.wait(timeout: .now() + 3) == .success)
        #expect(worker.send(2))
        DispatchQueue.global().async {
            worker.stop()
            events.finished.signal()
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while worker.send(3), ContinuousClock.now < deadline { Thread.sleep(forTimeInterval: 0.001) }
        #expect(!worker.send(4))
        #expect(events.finished.wait(timeout: .now() + 0.02) == .timedOut)
        events.resume.signal()
        #expect(events.finished.wait(timeout: .now() + 3) == .success)
        #expect(events.closed.wait(timeout: .now()) == .success)
        #expect(events.seen == [1])
        #expect(worker.waitStopped())
        worker.stop()
        #expect(!worker.send(5))
    }

    @Test func readWorkerCanReleaseItselfAndDiscardUnscheduledJobs() {
        let owner = Owner<SurfaceReadWorker<Int>>()
        let events = Events()
        func start() {
            let worker = SurfaceReadWorker<Int> { [device = Device(events)] item in
                let events = device.events
                _ = events.resume.wait(timeout: .now() + 3)
                _ = owner.take()
                events.record(item)
                events.finished.signal()
                return true
            }
            owner.put(worker)
            #expect(worker.send(1))
            #expect(worker.send(2))
        }
        start()
        events.resume.signal()
        #expect(events.finished.wait(timeout: .now() + 3) == .success)
        #expect(events.closed.wait(timeout: .now() + 3) == .success)
        #expect(events.seen == [1])
    }

    @Test func errorsStopWorkersAndReleaseCapturedDevices() {
        let events = Events()
        let poller = SurfaceCompletionWorker { [device = Device(events)] in
            device.events.record(0)
            throw Failure.lost
        }
        poller.wake()
        #expect(poller.wakeHandle.waitStopped(timeoutSeconds: 3))
        #expect(events.closed.wait(timeout: .now()) == .success)
        let reader = SurfaceReadWorker<Int> { [device = Device(events)] i in
            device.events.record(i)
            if i == 2_048 { throw Failure.lost }
            return true
        }
        for i in 1...2_048 { #expect(reader.send(i)) }
        #expect(reader.waitStopped(timeoutSeconds: 3))
        #expect(events.closed.wait(timeout: .now()) == .success)
        #expect(!reader.send(2_049))
        #expect(events.seen == Array(0...2_048))
        withExtendedLifetime((poller, reader)) {}
    }

    @Test func parkedResolvesStayOrderedAcrossNestedConfigures() {
        let gate = SurfaceConfigureGate()
        let queue = ParkedResolves<Int>()
        gate.beginConfigure()
        gate.beginConfigure()
        queue.park(1)
        gate.endConfigure()
        #expect(!queue.flush(gate: gate) { _ in Issue.record("resolve during configure") })
        queue.park(2)
        gate.endConfigure()
        var submitted: [Int] = []
        #expect(queue.flush(gate: gate) { submitted = $0 })
        #expect(submitted == [1, 2])
        #expect(queue.pendingCount == 0)
    }
}
#endif
