import Foundation
import XCTest
@testable import Rune

/// Recording `SessionLockTransport` standing in for upstream's `MockLockCompositor`
/// (`platform/session_lock_tests.rs`). Lock-surface requests (`ack_configure`, `destroy`) are
/// recorded by the tests from `SessionLockSurfaceRole` decisions, as the overlay would send them.
final class FakeSessionLockTransport: SessionLockTransport {
    enum Request: Equatable {
        case managerBound
        case lockRequested(lockId: UInt64)
        case lockDestroy(lockId: UInt64)
        case lockUnlockAndDestroy(lockId: UInt64)
        case getLockSurface(lockId: UInt64, surfaceId: UInt64, outputId: UInt32)
        case lockSurfaceAckConfigure(surfaceId: UInt64, serial: UInt32)
        case lockSurfaceDestroy(surfaceId: UInt64)
        case syncRequested(lockId: UInt64)
    }

    let advertiseManager: Bool
    var outputs: Set<UInt32>
    let autoReplySync: Bool
    private var managerBound = false
    var requests: [Request] = []
    var locallyDestroyedCallbacks: [UInt64] = []
    var queued: [SessionLockQueuedWireEvent] = []
    var fatal = false
    var nextFlush: SessionLockFlushResult = .ok
    var dispatchFails = false
    var pollCount = 0
    /// Runs on each `pollRead`, simulating the compositor answering while the client waits.
    var onPoll: ((FakeSessionLockTransport) -> SessionLockPollResult)?

    init(advertiseManager: Bool = true, outputs: Set<UInt32> = [10], autoReplySync: Bool = true) {
        self.advertiseManager = advertiseManager
        self.outputs = outputs
        self.autoReplySync = autoReplySync
    }

    var hasSessionLockManager: Bool { advertiseManager }

    func bindSessionLockManager() -> Bool {
        guard advertiseManager else { return false }
        if !managerBound {
            managerBound = true
            requests.append(.managerBound)
        }
        return true
    }

    var isConnectionFatal: Bool { fatal }
    func hasOutput(_ outputId: UInt32) -> Bool { outputs.contains(outputId) }
    var hasBufferedEvents: Bool { !queued.isEmpty }

    func sendLock(lockId: UInt64) { requests.append(.lockRequested(lockId: lockId)) }
    func sendDestroy(lockId: UInt64) { requests.append(.lockDestroy(lockId: lockId)) }
    func sendUnlockAndDestroy(lockId: UInt64) { requests.append(.lockUnlockAndDestroy(lockId: lockId)) }
    func sendGetLockSurface(lockId: UInt64, surfaceId: UInt64, outputId: UInt32) {
        requests.append(.getLockSurface(lockId: lockId, surfaceId: surfaceId, outputId: outputId))
    }
    func sendSync(lockId: UInt64) {
        requests.append(.syncRequested(lockId: lockId))
        if autoReplySync { queued.append(.unlockSyncDone(lockId: lockId)) }
    }
    func destroyLocalCallback(lockId: UInt64) { locallyDestroyedCallbacks.append(lockId) }

    func flush() -> SessionLockFlushResult {
        let result = nextFlush
        nextFlush = .ok
        return result
    }

    func dispatchPending() -> (events: [SessionLockQueuedWireEvent], failed: Bool) {
        let events = queued
        queued.removeAll()
        return (events, dispatchFails)
    }

    func pollRead(timeout: TimeInterval, wantWrite: Bool) -> SessionLockPollResult {
        pollCount += 1
        return onPoll?(self) ?? .timedOut
    }

    /// Requests recorded since `mark`.
    func since(_ mark: Int) -> [Request] { Array(requests[mark...]) }
}

/// Port of `platform/session_lock_tests.rs` wire-order tests (upstream 918f497da) against the
/// `SessionLockTransport` seam, plus the `role.rs` lock-surface decisions they exercise.
final class Sync3355DesktopWaylandSessionLockWireTests: XCTestCase {
    private func lockAndLocked(_ wire: SessionLockWire, _ fake: FakeSessionLockTransport) -> UInt64 {
        XCTAssertTrue(wire.requestLock().isEmpty)
        guard case .lockRequested(let lockId)? = fake.requests.last else {
            XCTFail("expected LockRequested, got \(fake.requests)")
            return 0
        }
        return lockId
    }

    func testWireLockSurfaceConfigureAckLockedUnlockAndSyncRoundtrip() {
        let fake = FakeSessionLockTransport(outputs: [10, 20], autoReplySync: false)
        let wire = SessionLockWire(transport: fake)
        XCTAssertTrue(wire.isSupported)
        XCTAssertFalse(wire.needsWaylandWake)

        // 1. Request lock: binds ext_session_lock_manager_v1 once and sends lock().
        XCTAssertTrue(wire.requestLock().isEmpty)
        XCTAssertTrue(wire.needsWaylandWake)
        XCTAssertEqual(fake.requests, [.managerBound, .lockRequested(lockId: 1)])
        let lockId: UInt64 = 1

        // Calling unlock before `locked` must be ignored and send nothing.
        var mark = fake.requests.count
        XCTAssertTrue(wire.requestUnlock().isEmpty)
        XCTAssertEqual(fake.since(mark), [])

        // 2. Create lock surface for output 10: sends get_lock_surface, no commit before configure.
        guard case .success(var surface) = SessionLockSurfaceRole.attach(shared: wire.shared, transport: fake, outputId: 10) else {
            return XCTFail("lock surface created")
        }
        XCTAssertEqual(fake.requests.last, .getLockSurface(lockId: lockId, surfaceId: surface.surfaceId, outputId: 10))
        XCTAssertFalse(surface.canCommitBufferless, "no wl_surface.commit before first ack_configure")
        // Duplicate lock surface on same output must be rejected client-side.
        mark = fake.requests.count
        guard case .failure(let dup) = SessionLockSurfaceRole.attach(shared: wire.shared, transport: fake, outputId: 10) else {
            return XCTFail("duplicate output must be refused")
        }
        XCTAssertEqual(dup, .duplicateOutput)
        XCTAssertEqual(fake.since(mark), [])

        // 3. Compositor sends configure(77, 1920, 1080) -> client ack_configure(77).
        if surface.handleConfigure(serial: 77, width: 1920, height: 1080, shared: wire.shared) {
            fake.requests.append(.lockSurfaceAckConfigure(surfaceId: surface.surfaceId, serial: 77))
        }
        XCTAssertEqual(surface.size, SessionLockMachine.Size(width: 1920, height: 1080))
        XCTAssertTrue(surface.configured)
        XCTAssertTrue(surface.canPresent())
        XCTAssertEqual(fake.requests.last, .lockSurfaceAckConfigure(surfaceId: surface.surfaceId, serial: 77))
        surface.notePresented()
        XCTAssertTrue(surface.canCommitBufferless)

        // 4. Compositor sends locked -> .active(.locked).
        fake.queued.append(.locked(lockId: lockId))
        XCTAssertEqual(wire.dispatch(), [.active(.locked)])

        // 5. Explicit unlock -> stops presenting immediately, sends unlock_and_destroy + sync.
        mark = fake.requests.count
        XCTAssertTrue(wire.requestUnlock().isEmpty)
        XCTAssertTrue(wire.isUnlocking)
        XCTAssertFalse(surface.canPresent(), "must stop presenting immediately after unlock")
        XCTAssertFalse(surface.canCommitBufferless)
        XCTAssertEqual(fake.since(mark), [.lockUnlockAndDestroy(lockId: lockId), .syncRequested(lockId: lockId)])

        // 6. Compositor answers sync -> Unlocked.
        fake.queued.append(.unlockSyncDone(lockId: lockId))
        XCTAssertEqual(wire.dispatch(), [.active(.unlocked)])
        XCTAssertFalse(wire.isUnlocking)
        XCTAssertFalse(wire.needsWaylandWake)

        // 7. Second lock cycle reuses the same ext_session_lock_manager_v1 (no second ManagerBound).
        XCTAssertEqual(surface.destroy(shared: wire.shared), .wireDestroy)
        mark = fake.requests.count
        XCTAssertTrue(wire.requestLock().isEmpty)
        XCTAssertEqual(fake.since(mark), [.lockRequested(lockId: 2)])
    }

    func testWireFinishedBeforeLockedDestroysLockAndSkipsUnconfiguredSurfaceDestroy() {
        let fake = FakeSessionLockTransport()
        let wire = SessionLockWire(transport: fake)
        let lockId = lockAndLocked(wire, fake)
        guard case .success(let surface) = SessionLockSurfaceRole.attach(shared: wire.shared, transport: fake, outputId: 10) else {
            return XCTFail("lock surface")
        }
        guard case .getLockSurface? = fake.requests.last else { return XCTFail("expected GetLockSurface") }

        // Compositor refuses lock before `locked` and before any `configure`.
        fake.queued.append(.finished(lockId: lockId))
        let mark = fake.requests.count
        XCTAssertEqual(wire.dispatch(), [.active(.finished)])
        XCTAssertEqual(fake.since(mark), [.lockDestroy(lockId: lockId)])
        XCTAssertTrue(surface.refused.load())
        XCTAssertFalse(surface.canPresent())

        // Dropping the unconfigured lock surface of a refused lock must NOT send wire destroy.
        XCTAssertEqual(surface.destroy(shared: wire.shared), .localOnly)
    }

    func testWireFinishedAfterLockedSendsUnlockAndDestroyNotDestroy() {
        let fake = FakeSessionLockTransport()
        let wire = SessionLockWire(transport: fake)
        let lockId = lockAndLocked(wire, fake)
        fake.queued.append(.locked(lockId: lockId))
        XCTAssertEqual(wire.dispatch(), [.active(.locked)])

        fake.queued.append(.finished(lockId: lockId))
        let mark = fake.requests.count
        XCTAssertEqual(wire.dispatch(), [.active(.finished)])
        XCTAssertEqual(fake.since(mark), [.lockUnlockAndDestroy(lockId: lockId)])
    }

    func testWireDroppingHeldLockOrSurfaceNeverUnlocks() {
        let fake = FakeSessionLockTransport()
        var wire: SessionLockWire? = SessionLockWire(transport: fake)
        let shared = wire!.shared
        let lockId = lockAndLocked(wire!, fake)
        guard case .success(var surface) = SessionLockSurfaceRole.attach(shared: shared, transport: fake, outputId: 10) else {
            return XCTFail("lock surface")
        }
        XCTAssertTrue(surface.handleConfigure(serial: 1, width: 800, height: 600, shared: shared))
        fake.queued.append(.locked(lockId: lockId))
        XCTAssertEqual(wire!.dispatch(), [.active(.locked)])

        // Dropping the lock surface destroys the surface only, NEVER the lock.
        var mark = fake.requests.count
        if surface.destroy(shared: shared) == .wireDestroy {
            fake.requests.append(.lockSurfaceDestroy(surfaceId: surface.surfaceId))
        }
        XCTAssertEqual(fake.since(mark), [.lockSurfaceDestroy(surfaceId: surface.surfaceId)])
        XCTAssertTrue(shared.machineState.isLocked)

        // Releasing SessionLockWire while Locked must send NEITHER destroy NOR unlock_and_destroy.
        mark = fake.requests.count
        wire = nil
        XCTAssertEqual(fake.since(mark), [])
        XCTAssertEqual(fake.locallyDestroyedCallbacks, [])
        XCTAssertTrue(shared.machineState.isLocked)
    }

    func testWireOutputRemovalEndsLockSurfaceWithoutFailingLock() {
        let fake = FakeSessionLockTransport(outputs: [10, 20])
        let wire = SessionLockWire(transport: fake)
        let lockId = lockAndLocked(wire, fake)
        fake.queued.append(.locked(lockId: lockId))
        XCTAssertEqual(wire.dispatch(), [.active(.locked)])

        guard case .success(var s20) = SessionLockSurfaceRole.attach(shared: wire.shared, transport: fake, outputId: 20) else {
            return XCTFail("lock surface on output 20")
        }
        XCTAssertTrue(s20.handleConfigure(serial: 5, width: 1920, height: 1080, shared: wire.shared))

        // Unplug output 20 while locked.
        fake.outputs.remove(20)
        wire.shared.noteOutputRemoved(20)
        XCTAssertFalse(wire.shared.machineState.hasOutput(20))
        XCTAssertTrue(wire.needsWaylandWake, "session lock stays active after one output unplugs")
        XCTAssertTrue(wire.shared.machineState.isLocked)
        // A vanished output can no longer receive a lock surface.
        guard case .failure(.outputGone) = SessionLockSurfaceRole.attach(shared: wire.shared, transport: fake, outputId: 20) else {
            return XCTFail("expected outputGone")
        }
    }

    func testWireCompositorWithoutManagerReportsUnsupported() {
        let fake = FakeSessionLockTransport(advertiseManager: false)
        let wire = SessionLockWire(transport: fake)
        XCTAssertFalse(wire.isSupported)
        let outcomes = wire.requestLock()
        XCTAssertEqual(outcomes, [.active(.unsupported(SessionLockReason.noManager))])
        XCTAssertEqual(fake.requests, [])
    }

    func testWireWaitForUnlockSyncCompletesRoundtripOnExit() {
        let fake = FakeSessionLockTransport(autoReplySync: false)
        let wire = SessionLockWire(transport: fake)
        let lockId = lockAndLocked(wire, fake)
        fake.queued.append(.locked(lockId: lockId))
        XCTAssertEqual(wire.dispatch(), [.active(.locked)])

        XCTAssertTrue(wire.requestUnlock().isEmpty)
        XCTAssertEqual(Array(fake.requests.suffix(2)), [.lockUnlockAndDestroy(lockId: lockId), .syncRequested(lockId: lockId)])
        // Answer sync while wait_for_unlock_sync polls.
        fake.onPoll = { fake in
            fake.queued.append(.unlockSyncDone(lockId: lockId))
            return .read
        }
        let outcomes = wire.waitForUnlockSync(timeout: 2)
        XCTAssertEqual(outcomes, [.active(.unlocked)])
        XCTAssertFalse(wire.isUnlocking)
        XCTAssertEqual(fake.pollCount, 1)
    }

    func testWireWaitForUnlockSyncGivesUpOnFrozenCompositor() {
        let fake = FakeSessionLockTransport(autoReplySync: false)
        let wire = SessionLockWire(transport: fake)
        let lockId = lockAndLocked(wire, fake)
        fake.queued.append(.locked(lockId: lockId))
        _ = wire.dispatch()
        _ = wire.requestUnlock()
        XCTAssertEqual(wire.waitForUnlockSync(timeout: 0.05), [])
        XCTAssertTrue(wire.isUnlocking)
        XCTAssertEqual(wire.waitForUnlockSync(timeout: 0), [], "zero budget never polls past the deadline")
    }

    func testWireConnectionFailureWhileUnlockingReportsLossAndDropsLocalCallback() {
        let fake = FakeSessionLockTransport(autoReplySync: false)
        let wire = SessionLockWire(transport: fake)
        let lockId = lockAndLocked(wire, fake)
        fake.queued.append(.locked(lockId: lockId))
        _ = wire.dispatch()
        _ = wire.requestUnlock()

        fake.dispatchFails = true
        let mark = fake.requests.count
        XCTAssertEqual(wire.dispatch(), [.active(.connectionLost)])
        XCTAssertEqual(fake.since(mark), [], "connection failure sends no wire requests")
        XCTAssertEqual(fake.locallyDestroyedCallbacks, [lockId])
        XCTAssertFalse(wire.isSupported)
        XCTAssertFalse(wire.needsWaylandWake)
        XCTAssertEqual(wire.requestLock(), [.active(.connectionLost)])
    }

    func testWireFlushWouldBlockDefersAndReportsPendingEvents() {
        let fake = FakeSessionLockTransport()
        let wire = SessionLockWire(transport: fake)
        fake.nextFlush = .wouldBlock
        XCTAssertTrue(wire.requestLock().isEmpty)
        XCTAssertTrue(wire.hasPendingEvents, "deferred flush retries on the next turn")
        XCTAssertTrue(wire.dispatch().isEmpty)
        XCTAssertFalse(wire.hasPendingEvents)

        // A hard flush failure leaves the state of the remote lock unknown.
        let failing = FakeSessionLockTransport()
        let wire2 = SessionLockWire(transport: failing)
        failing.nextFlush = .failed
        XCTAssertEqual(wire2.requestLock(), [.active(.connectionLost)])
    }

    func testConnectionLostDuringLockingOrHoldingStopsSurfacesWithoutUnlocking() throws {
        for locked in [false, true] {
            let fake = FakeSessionLockTransport()
            let wire = SessionLockWire(transport: fake)
            let lock = lockAndLocked(wire, fake)
            let surface = try SessionLockSurfaceRole.attach(shared: wire.shared, transport: fake, outputId: 10).get()
            if locked {
                fake.queued.append(.locked(lockId: lock))
                XCTAssertEqual(wire.dispatch(), [.active(.locked)])
            }
            let sent = fake.requests
            fake.fatal = true
            XCTAssertEqual(wire.requestUnlock(), [.active(.connectionLost)])
            XCTAssertFalse(surface.canPresent())
            XCTAssertFalse(wire.isSupported)
            XCTAssertFalse(wire.isUnlocking)
            XCTAssertEqual(wire.dispatch(), [])
            XCTAssertEqual(wire.requestLock(), [.active(.connectionLost)])
            XCTAssertEqual(fake.requests, sent)
        }
    }

    func testWaitingForUnlockSyncReportsDisconnect() {
        let fake = FakeSessionLockTransport(autoReplySync: false)
        let wire = SessionLockWire(transport: fake)
        let lock = lockAndLocked(wire, fake)
        fake.queued.append(.locked(lockId: lock))
        _ = wire.dispatch()
        _ = wire.requestUnlock()
        fake.onPoll = { _ in .failed }
        XCTAssertEqual(wire.waitForUnlockSync(timeout: 0.5), [.active(.connectionLost)])
        XCTAssertEqual(fake.locallyDestroyedCallbacks, [lock])
        XCTAssertEqual(fake.pollCount, 1)
        XCTAssertFalse(wire.hasPendingEvents)
    }

    func testDuplicateLockOnWireIsRejected() {
        let fake = FakeSessionLockTransport()
        let wire = SessionLockWire(transport: fake)
        _ = lockAndLocked(wire, fake)
        XCTAssertEqual(wire.requestLock(), [.duplicate(SessionLockReason.alreadyActive)])
    }

    func testLockSurfaceRoleIgnoresConfigureAfterLockEnds() {
        let shared = SharedSessionLock()
        let fake = FakeSessionLockTransport()
        guard case .failure(.noActiveLock) = SessionLockSurfaceRole.attach(shared: shared, transport: fake, outputId: 10) else {
            return XCTFail("no active lock")
        }
        let wire = SessionLockWire(transport: fake, shared: shared)
        _ = lockAndLocked(wire, fake)
        guard case .success(var role) = SessionLockSurfaceRole.attach(shared: shared, transport: fake, outputId: 10) else {
            return XCTFail("attach")
        }
        XCTAssertFalse(role.handleConfigure(serial: 1, width: 10, height: 10, shared: shared, closing: true))
        role.alive.store(false)
        XCTAssertFalse(role.handleConfigure(serial: 2, width: 10, height: 10, shared: shared))
        XCTAssertFalse(role.configured)
        XCTAssertFalse(role.canPresent())
    }
}
