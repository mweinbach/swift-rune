#if (os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
import Dispatch
import Foundation
import Testing
@testable import Rune

@Suite("Context-bound GPU warm-up", .serialized)
struct OpenGLWarmupTests {
    private final class Handles: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [GpuHandle] = []

        var seen: [GpuHandle] { lock.withLock { values } }

        func observe(_ handle: GpuHandle) {
            let version = handle.withOpenGL { resolver -> String? in
                guard let address = resolver("glGetString") else { return nil }
                let get = unsafeBitCast(address, to: (@convention(c) (UInt32) -> UnsafePointer<CChar>?).self)
                return get(0x1F02).map { String(cString: $0) }
            }
            #expect(version.flatMap { $0 }?.isEmpty == false)
            lock.withLock { values.append(handle) }
        }
    }

    private func context(_ body: (PortableGLRenderer) throws -> Void) throws {
        let gl = try OffscreenGLContext()
        defer { gl.close() }
        let renderer = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES)
        defer { renderer.close() }
        try body(renderer)
    }

    @Test func liveWarmUsesTheOwningThreadAndDevice() throws {
        let app = NSObject()
        let observed = Handles()
        let ready = DispatchSemaphore(value: 0)
        let slot = OpenGLWarmup()
        try context { renderer in
            slot.attach(renderer, app: app, wake: Waker { ready.signal() })
            defer { slot.detach(renderer.compositorDeviceKey) }
            slot.start(features: [.immediates], app: app) { observed.observe($0) }
            #expect(ready.wait(timeout: .now() + 1) == .success)
            #expect(slot.pending(renderer))
            #expect(observed.seen.isEmpty)
            slot.drain(renderer)
            #expect(!slot.pending(renderer))
            #expect(observed.seen.count == 1)
            let handle = try #require(observed.seen.first)
            #expect(handle.key == renderer.compositorDeviceKey)
            #expect(handle.limits == renderer.gpuLimits)
            #expect(!handle.isLost)
            #expect(handle.withOpenGL { _ in true } == nil)
            let denied = DispatchSemaphore(value: 0)
            renderer.deviceAccess.perform {
                #expect(handle.withOpenGL { _ in true } == true)
                Thread.detachNewThread {
                    if handle.withOpenGL({ _ in true }) == nil { denied.signal() }
                }
                #expect(denied.wait(timeout: .now() + 3) == .success)
            }
            #expect(slot.status.liveWorkers == 0)
        }
        #expect(observed.seen.first?.isLost == true)
        #expect(slot.shutdown(timeout: 1))
    }

    @Test func nestedScopesRestoreThePreviousDevice() throws {
        try context { first in
            let outer = first.deviceAccess.handle
            try first.deviceAccess.perform {
                try context { second in
                    let inner = second.deviceAccess.handle
                    #expect(inner.key != outer.key)
                    second.deviceAccess.perform {
                        #expect(outer.withOpenGL { _ in true } == nil)
                        #expect(inner.withOpenGL { _ in true } == true)
                    }
                }
                #expect(outer.withOpenGL { _ in true } == true)
            }
            #expect(outer.withOpenGL { _ in true } == nil)
        }
    }

    @Test func cancellationAndLostOwnersDoNotRunCallbacks() throws {
        let app = NSObject()
        let slot = OpenGLWarmup()
        let owner = GpuLossLatch()
        let observed = Handles()
        try context { renderer in
            slot.attach(renderer, app: app, wake: Waker())
            slot.start(app: app, owner: owner) { observed.observe($0) }
            owner.recordFailure(kind: .initFailed, message: "startup failed")
            slot.drain(renderer)
            slot.start(app: app, owner: owner) { observed.observe($0) }
            #expect(!slot.pending(renderer))
            slot.start(app: app) { observed.observe($0) }
            #expect(slot.pending(renderer))
            #expect(slot.shutdown(timeout: 1))
            slot.drain(renderer)
            #expect(observed.seen.isEmpty)
            #expect(slot.status == .done(timedOutWorkers: 0))
            slot.detach(renderer.compositorDeviceKey)
        }
    }

    @Test func missingFeaturesOnlyFailTheirOwner() throws {
        let app = NSObject()
        let slot = OpenGLWarmup()
        let owner = GpuLossLatch()
        let other = GpuLossLatch()
        let observed = Handles()
        try context { renderer in
            slot.attach(renderer, app: app, wake: Waker())
            slot.start(features: [.accelerationStructureBindingArray], app: app, owner: owner) { observed.observe($0) }
            slot.start(features: [.immediates], app: app, owner: other) { observed.observe($0) }
            slot.drain(renderer)
            #expect(owner.kind == .initFailed)
            #expect(!other.isFailed)
            #expect(!renderer.gpuTracker.isLost)
            #expect(observed.seen.count == 1)
            slot.detach(renderer.compositorDeviceKey)
        }
    }

    @Test func slowBuildAndHandoverLingerFromCompletion() {
        var lifetime = WarmMachine.Lifetime()
        let begin = lifetime.start(linger: 30, now: 0)
        #expect(begin == [.spawnWorker])
        let extended = lifetime.start(linger: 60, now: 28)
        #expect(extended.isEmpty)
        let made = lifetime.step(.buildFinished(ok: true, now: 100))
        #expect(made.contains(.storePayload))
        #expect(lifetime.state == .parked(until: 160, workers: 1))
        let take = lifetime.beginWarmFrame(linger: 30, now: 110)
        #expect(take.contains(.takePayload))
        let drawn = lifetime.step(.finishWarmFrame(ok: true, now: 210))
        #expect(drawn.contains(.notifyDone) && drawn.contains(.storePayload))
        #expect(lifetime.state == .parked(until: 260, workers: 1))
        let tick = lifetime.step(.tick(now: 261))
        #expect(tick.contains(.dropPayload))
        _ = lifetime.step(.workerExited)
        #expect(lifetime.state == .initial)
    }

    @Test func discardCannotReviveAnIncompatibleBuild() {
        var lifetime = WarmMachine.Lifetime()
        _ = lifetime.start(linger: 30, now: 0)
        _ = lifetime.step(.discard(now: 1))
        let stale = lifetime.start(linger: 300, now: 2)
        #expect(stale.isEmpty && lifetime.discarded)
        let result = lifetime.step(.buildFinished(ok: true, now: 3))
        #expect(result.contains(.dropPayload))
        #expect(!result.contains(.storePayload))
        _ = lifetime.step(.workerExited)
        let fresh = lifetime.start(linger: 30, now: 5)
        #expect(fresh.contains(.spawnWorker))
    }

    @Test func stoppedSlotOnlyReopensAfterTheLastWorkerDrops() throws {
        let slot = OpenGLWarmup()
        var worker = slot.registerWorker()
        #expect(worker != nil)
        #expect(slot.status.liveWorkers == 1)
        slot.cancel()
        #expect(!slot.shutdown(timeout: 0))
        #expect(slot.status == .done(timedOutWorkers: 1))
        slot.reopen()
        #expect(slot.registerWorker() == nil)
        worker = nil
        #expect(slot.status == .done(timedOutWorkers: 0))
        slot.reopen()
        #expect(slot.status == .initial)
        #expect(slot.shutdown(timeout: 1))
    }

    @Test func policyChangesInvalidatePublishedHandoverResultsAfterWorkersDrain() throws {
        let slot = OpenGLWarmup()
        func build() throws -> OpenGLWarmup.Ticket {
            let worker = try #require(slot.registerWorker())
            #expect(worker.ticket.isCurrent)
            return worker.ticket
        }
        let old = try build()
        #expect(slot.status.liveWorkers == 0)
        slot.discard()
        #expect(!old.isCurrent)
        let renewed = try build()
        #expect(renewed.isCurrent)
        #expect(slot.shutdown(timeout: 1))
        slot.reopen()
        #expect(!renewed.isCurrent)
        let fresh = try build()
        #expect(fresh.isCurrent)
        slot.cancel()
        #expect(!fresh.isCurrent)
    }

    @Test func windowWarmUsesTheFirstMatchingDisplayAndEvictsStaleCallbacks() throws {
        let slot = OpenGLWarmup(presented: true)
        let app = NSObject()
        let observed = Handles()
        let second = Handles()
        slot.start(app: app) { observed.observe($0) }
        slot.start(app: app) { second.observe($0) }
        #expect(slot.status.liveWorkers == 0)
        #expect(slot.displayGeneration == 0)
        slot.setDisplay(true)
        let firstDisplay = slot.displayGeneration
        #expect(firstDisplay != 0)
        try context { renderer in
            let other = NSObject()
            slot.attach(renderer, app: other, wake: Waker())
            #expect(!slot.pending(renderer))
            slot.detach(renderer.compositorDeviceKey)
            slot.attach(renderer, app: app, wake: Waker())
            #expect(slot.pending(renderer))
            slot.drain(renderer)
            #expect(observed.seen.first?.key == renderer.compositorDeviceKey)
            #expect(second.seen.isEmpty)
            slot.start(app: app) { second.observe($0) }
            #expect(slot.pending(renderer))
            slot.setDisplay(false)
            #expect(slot.displayGeneration == 0)
            #expect(!slot.pending(renderer))
            slot.setDisplay(true)
            #expect(slot.displayGeneration != firstDisplay)
            slot.drain(renderer)
            #expect(second.seen.isEmpty)
        }
        slot.setDisplay(false)
        #expect(slot.shutdown(timeout: 1))
    }

    @Test func discardedDisplayReservationsCannotLeakIntoTheNextApplication() throws {
        let slot = OpenGLWarmup(presented: true)
        let observed = Handles()
        let app = NSObject()
        slot.start(app: app) { observed.observe($0) }
        slot.discard()
        slot.setDisplay(true)
        try context { renderer in
            slot.attach(renderer, app: app, wake: Waker())
            #expect(!slot.pending(renderer))
            slot.drain(renderer)
            #expect(observed.seen.isEmpty)
            slot.detach(renderer.compositorDeviceKey)
        }
        slot.setDisplay(false)
    }

    @Test func validationDuringLivePrepareTripsOnlyTheAttachedOwner() throws {
        let app = NSObject()
        let slot = OpenGLWarmup()
        let owner = GpuLossLatch()
        let next = GpuLossLatch()
        let observed = Handles()
        try context { renderer in
            slot.attach(renderer, app: app, wake: Waker())
            defer { slot.detach(renderer.compositorDeviceKey) }
            slot.start(app: app, owner: owner) { handle in
                handle.withOpenGL { resolver in
                    guard let address = resolver("glEnable") else { return }
                    let enable = unsafeBitCast(address, to: (@convention(c) (UInt32) -> Void).self)
                    enable(0xffff_ffff) // GL_INVALID_ENUM
                }
            }
            slot.start(app: app, owner: next) { observed.observe($0) }
            slot.drain(renderer)
            #expect(owner.kind == .uncapturedError)
            #expect(!renderer.gpuTracker.isLost)
            #expect(observed.seen.count == 1)
            #expect(!next.isFailed)
            renderer.gpuTracker.markLost(reason: "after warm-up")
            #expect(!next.isFailed)
        }
    }

    @Test func parkedDeviceLossRetainsTheInitiatingOwnerWithoutRevivingTheSlot() throws {
        final class Tracker: @unchecked Sendable {
            let lock = NSLock()
            private var value: GpuDeviceTracker?
            func accept(_ device: GpuDeviceTracker?) { lock.withLock { value = device } }
            var device: GpuDeviceTracker? { lock.withLock { value } }
        }
        let captured = Tracker()
        let slot = OpenGLWarmup()
        defer { _ = slot.shutdown(timeout: 10) }
        let owner = GpuLossLatch()
        let ready = DispatchSemaphore(value: 0)
        slot.start(owner: owner) { _ in
            captured.accept(OpenGLDeviceAccess.current?.lease.tracker)
            ready.signal()
        }
        try #require(ready.wait(timeout: .now() + 15) == .success)
        let device = try #require(captured.device)
        let end = ProcessInfo.processInfo.systemUptime + 5
        while case .running = slot.status, ProcessInfo.processInfo.systemUptime < end {
            Thread.sleep(forTimeInterval: 0.001)
        }
        guard case .parked = slot.status else {
            Issue.record("Expected an unclaimed device to be parked")
            return
        }
        device.markLost(reason: "test device removed while parked")
        #expect(owner.kind == .deviceLost)
        #expect(slot.shutdown(timeout: 5))
        #expect(slot.status.liveWorkers == 0)
    }

    @Test func earlyWarmExtendsOneLeaseAndReleasesOnShutdown() throws {
        let first = Handles()
        let other = Handles()
        let entered = DispatchSemaphore(value: 0)
        let leave = DispatchSemaphore(value: 0)
        let owner = GpuLossLatch()
        let slot = OpenGLWarmup()
        slot.start(owner: owner) { handle in
            first.observe(handle)
            entered.signal()
            _ = leave.wait(timeout: .now() + 10)
        }
        defer {
            leave.signal()
            _ = slot.shutdown(timeout: 10)
        }
        try #require(entered.wait(timeout: .now() + 15) == .success)
        let readyAt = try #require(gpuReadyInstant())
        #expect(readyAt <= RuneExecutionContext.hostUptime)
        slot.start { other.observe($0) }
        #expect(slot.status.liveWorkers == 1)
        #expect(first.seen.first?.isLost == false)
        #expect(!owner.isFailed)
        leave.signal()
        #expect(slot.shutdown(timeout: 10))
        #expect(slot.status == .done(timedOutWorkers: 0))
        #expect(first.seen.first?.isLost == true)
        #expect(other.seen.isEmpty)
        #expect(gpuReadyInstant() == readyAt)
    }
}
#endif
