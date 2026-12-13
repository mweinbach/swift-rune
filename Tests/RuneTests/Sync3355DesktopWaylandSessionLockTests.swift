import Foundation
import XCTest
@testable import Rune

/// Thread-safe event sink for `@Sendable` session-lock callbacks.
final class SessionLockEventSink: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [SessionLockEvent] = []

    var events: [SessionLockEvent] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    var callback: OnSessionLockEvent {
        { [self] event in
            lock.lock()
            storage.append(event)
            lock.unlock()
        }
    }
}

private func isUnsupported(_ event: SessionLockEvent?) -> Bool {
    if case .unsupported? = event { return true }
    return false
}

/// Ports of `session_lock_tests.rs` and `window/session_lock_tests.rs` (upstream 918f497da), plus
/// controller/hub coverage of the `AppHandle::lock_session` flow.
final class Sync3355DesktopWaylandSessionLockTests: XCTestCase {
    // MARK: - session_lock_tests.rs

    func testDroppingHandleNeverEnqueuesUnlock() {
        let localHub = SessionLockHub()
        var handle: SessionLockHandle? = localHub.pushLock { _ in }
        XCTAssertFalse(handle!.isLocked)
        let commands = localHub.drain()
        XCTAssertEqual(commands.count, 1)
        XCTAssertTrue(commands[0].isLock)

        handle = nil
        XCTAssertTrue(localHub.drain().isEmpty, "dropping SessionLockHandle must never enqueue unlock")
    }

    func testHandleLockedStateTracksFlagAcrossCopies() {
        let state = SessionLockHandleState()
        let handle = SessionLockHandle(state: state, hub: nil)
        let copy = handle
        XCTAssertFalse(handle.isLocked)
        XCTAssertFalse(copy.isLocked)

        state.setLocked(true)
        XCTAssertTrue(handle.isLocked)
        XCTAssertTrue(copy.isLocked)

        state.setLocked(false)
        XCTAssertFalse(handle.isLocked)
        XCTAssertFalse(copy.isLocked)
    }

    func testSessionLockSupportedDefaultsToFalseWithoutConnectedWaylandDisplay() {
        XCTAssertFalse(sessionLockSupported())
    }

    // MARK: - window/session_lock_tests.rs

    func testNonWaylandControllerReportsUnsupportedAndNeverLocks() {
        let ctrl = SessionLockController(hub: SessionLockHub())
        let sink = SessionLockEventSink()
        let handle = SessionLockHandleState()
        ctrl.handleCommand(.lock(onEvent: sink.callback, handle: handle))
        XCTAssertFalse(handle.isLocked)
        XCTAssertEqual(sink.events, [.unsupported(SessionLockReason.requiresWayland)])
        XCTAssertFalse(ctrl.needsWaylandWake)
        XCTAssertFalse(ctrl.hasPendingWaylandEvents)
    }

    func testUnlockWithoutActiveLockIsANoOp() {
        let ctrl = SessionLockController(hub: SessionLockHub())
        ctrl.handleCommand(.unlock(target: nil))
        ctrl.handleCommand(.unlock(target: SessionLockHandleState()))
        XCTAssertEqual(ctrl.fallbackState, .idle)
    }

    // MARK: - Controller + hub + wire

    func testControllerDrivesFullLockCycleThroughHubAndWire() {
        let hub = SessionLockHub()
        let fake = FakeSessionLockTransport(autoReplySync: false)
        let wire = SessionLockWire(transport: fake)
        let ctrl = SessionLockController(hub: hub)
        let wakes = SessionLockEventSink()
        let sink = SessionLockEventSink()

        // A lock queued before the event loop connects is drained by `resumed`.
        let handle = hub.pushLock(sink.callback)
        ctrl.resumed(wake: { wakes.callback(.locked) }, wire: wire)
        XCTAssertTrue(hub.isSupported)
        XCTAssertEqual(wakes.events.count, 1, "connect wakes when commands were already queued")
        XCTAssertEqual(fake.requests, [.managerBound, .lockRequested(lockId: 1)])
        XCTAssertTrue(ctrl.needsWaylandWake)
        XCTAssertFalse(handle.isLocked)

        // Unlock before Locked is ignored on the wire.
        handle.unlock()
        ctrl.poll()
        XCTAssertEqual(fake.requests.count, 2)

        fake.queued.append(.locked(lockId: 1))
        ctrl.poll()
        XCTAssertEqual(sink.events, [.locked])
        XCTAssertTrue(handle.isLocked)

        handle.unlock()
        ctrl.poll()
        // Upstream clears the flag only when Unlocked/Finished is delivered.
        XCTAssertTrue(handle.isLocked)
        XCTAssertEqual(Array(fake.requests.suffix(2)), [.lockUnlockAndDestroy(lockId: 1), .syncRequested(lockId: 1)])

        fake.queued.append(.unlockSyncDone(lockId: 1))
        ctrl.poll()
        XCTAssertFalse(handle.isLocked)
        XCTAssertEqual(sink.events, [.locked, .unlocked])
        XCTAssertFalse(ctrl.needsWaylandWake)
        XCTAssertNil(ctrl.active)
    }

    func testStaleHandleFromPreviousCycleCannotUnlockLaterLock() {
        let hub = SessionLockHub()
        let fake = FakeSessionLockTransport()
        let ctrl = SessionLockController(hub: hub)
        ctrl.resumed(wake: {}, wire: SessionLockWire(transport: fake))

        let first = hub.pushLock { _ in }
        ctrl.poll()
        fake.queued.append(.locked(lockId: 1))
        ctrl.poll()
        first.unlock()
        ctrl.poll() // sends unlock_and_destroy + sync (auto-replied)
        ctrl.poll() // dispatches the sync reply -> Unlocked
        XCTAssertNil(ctrl.active)

        let sink = SessionLockEventSink()
        let second = hub.pushLock(sink.callback)
        ctrl.poll()
        fake.queued.append(.locked(lockId: 2))
        ctrl.poll()
        XCTAssertTrue(second.isLocked)

        let mark = fake.requests.count
        first.unlock()
        ctrl.poll()
        XCTAssertEqual(fake.since(mark), [], "stale handle must not unlock a later lock")
        XCTAssertTrue(second.isLocked)

        // `AppHandle.unlockSession()` (target nil) unlocks whatever lock is active.
        hub.pushUnlock(nil)
        ctrl.poll()
        XCTAssertEqual(fake.since(mark), [.lockUnlockAndDestroy(lockId: 2), .syncRequested(lockId: 2)])
        ctrl.poll()
        XCTAssertEqual(sink.events, [.locked, .unlocked])
    }

    func testDuplicateLockNotifiesOnlyTheNewCaller() {
        let hub = SessionLockHub()
        let fake = FakeSessionLockTransport()
        let ctrl = SessionLockController(hub: hub)
        ctrl.resumed(wake: {}, wire: SessionLockWire(transport: fake))
        let firstSink = SessionLockEventSink()
        let secondSink = SessionLockEventSink()
        let first = hub.pushLock(firstSink.callback)
        ctrl.poll()
        let second = hub.pushLock(secondSink.callback)
        ctrl.poll()
        XCTAssertEqual(secondSink.events, [.unsupported(SessionLockReason.alreadyActive)])
        XCTAssertEqual(firstSink.events, [])
        XCTAssertFalse(second.isLocked)

        fake.queued.append(.locked(lockId: 1))
        ctrl.poll()
        XCTAssertTrue(first.isLocked)
        XCTAssertEqual(firstSink.events, [.locked])
    }

    func testCompositorWithoutManagerDeliversUnsupportedThroughController() {
        let hub = SessionLockHub()
        let ctrl = SessionLockController(hub: hub)
        ctrl.resumed(wake: {}, wire: SessionLockWire(transport: FakeSessionLockTransport(advertiseManager: false)))
        XCTAssertFalse(hub.isSupported)
        let sink = SessionLockEventSink()
        _ = hub.pushLock(sink.callback)
        ctrl.poll()
        XCTAssertEqual(sink.events, [.unsupported(SessionLockReason.noManager)])
        XCTAssertNil(ctrl.active)
    }

    func testFallbackLostConnectionDistinguishesUnsupportedFromDestroyedDisplay() {
        let hub = SessionLockHub()
        let ctrl = SessionLockController(hub: hub)
        let sink = SessionLockEventSink()
        ctrl.resumed(wake: {}, wire: nil, displayFailed: true)
        _ = hub.pushLock(sink.callback)
        ctrl.poll()
        XCTAssertEqual(sink.events, [.connectionLost])
        XCTAssertFalse(hub.isSupported)
    }

    func testDisplayLostWhileSecondCallerArrivesEndsBothRequests() {
        let hub = SessionLockHub()
        let fake = FakeSessionLockTransport()
        let ctrl = SessionLockController(hub: hub)
        ctrl.resumed(wake: {}, wire: SessionLockWire(transport: fake))
        let firstSink = SessionLockEventSink(), secondSink = SessionLockEventSink()
        let first = hub.pushLock(firstSink.callback)
        ctrl.poll()
        fake.queued.append(.locked(lockId: 1))
        ctrl.poll()
        XCTAssertTrue(first.isLocked)
        fake.fatal = true
        ctrl.handleCommand(.lock(onEvent: secondSink.callback, handle: SessionLockHandleState()))
        XCTAssertEqual(firstSink.events, [.locked, .connectionLost])
        XCTAssertEqual(secondSink.events, [.connectionLost])
        XCTAssertFalse(first.isLocked)
        XCTAssertNil(ctrl.active)
        XCTAssertFalse(hub.isSupported)
    }

    func testCommandsQueuedInCallbacksWaitForTheNextOverlaySnapshot() {
        let hub = SessionLockHub()
        let fake = FakeSessionLockTransport(autoReplySync: false)
        let ctrl = SessionLockController(hub: hub)
        ctrl.resumed(wake: {}, wire: SessionLockWire(transport: fake))
        let handle = hub.pushLock { event in
            if event == .locked { hub.pushUnlock(nil) }
        }
        ctrl.poll()
        fake.queued.append(.locked(lockId: 1))
        let sent = fake.requests.count
        ctrl.poll()
        XCTAssertTrue(handle.isLocked)
        XCTAssertEqual(fake.since(sent), [])
        ctrl.poll()
        XCTAssertEqual(fake.since(sent), [.lockUnlockAndDestroy(lockId: 1), .syncRequested(lockId: 1)])
    }

    func testOnlyLiveDisplaysReleasePendingNativeCallbacks() {
        for displayClosed in [false, true] {
            let hub = SessionLockHub()
            let fake = FakeSessionLockTransport(autoReplySync: false)
            let ctrl = SessionLockController(hub: hub)
            ctrl.resumed(wake: {}, wire: SessionLockWire(transport: fake))
            let handle = hub.pushLock { _ in }
            ctrl.poll()
            fake.queued.append(.locked(lockId: 1))
            ctrl.poll()
            handle.unlock()
            ctrl.poll()
            XCTAssertTrue(ctrl.needsWaylandWake)
            let sent = fake.requests.count
            if displayClosed { ctrl.forgetWayland() } else { ctrl.releaseWayland() }
            XCTAssertNil(ctrl.wire)
            XCTAssertEqual(fake.since(sent), [])
            XCTAssertEqual(fake.locallyDestroyedCallbacks, displayClosed ? [] : [1])
        }
    }

    func testExitingDrainsLastUnlockAndWaitsForSyncThenDisconnects() {
        let hub = SessionLockHub()
        let fake = FakeSessionLockTransport(autoReplySync: false)
        let ctrl = SessionLockController(hub: hub)
        ctrl.resumed(wake: {}, wire: SessionLockWire(transport: fake))
        let sink = SessionLockEventSink()
        let handle = hub.pushLock(sink.callback)
        ctrl.poll()
        fake.queued.append(.locked(lockId: 1))
        ctrl.poll()

        // `unlockSession(); quit()` in the same turn, plus a late lock that exit must ignore.
        handle.unlock()
        _ = hub.pushLock { _ in XCTFail("lock queued at exit must not run") }
        fake.onPoll = { fake in
            fake.queued.append(.unlockSyncDone(lockId: 1))
            return .read
        }
        ctrl.exiting(timeout: 1)
        XCTAssertEqual(sink.events, [.locked, .unlocked])
        XCTAssertFalse(hub.isConnected)
        XCTAssertFalse(hub.isSupported)
        XCTAssertTrue(hub.drain().isEmpty)
    }

    func testExitingWhileLockedLeavesSessionLocked() {
        let hub = SessionLockHub()
        let fake = FakeSessionLockTransport()
        let ctrl = SessionLockController(hub: hub)
        ctrl.resumed(wake: {}, wire: SessionLockWire(transport: fake))
        let handle = hub.pushLock { _ in }
        ctrl.poll()
        fake.queued.append(.locked(lockId: 1))
        ctrl.poll()
        let mark = fake.requests.count
        ctrl.exiting(timeout: 0.05)
        XCTAssertEqual(fake.since(mark), [], "fail-closed: exit never unlocks")
        XCTAssertTrue(handle.isLocked)
    }

    func testDetachedPumpDeliversUnsupportedOnlyWithoutEventLoop() {
        let hub = SessionLockHub()
        let pump = SessionLockDetachedPump(hub: hub)
        let sink = SessionLockEventSink()
        let handle = hub.pushLock(sink.callback)
        XCTAssertTrue(pump.pumpIfDetached())
        XCTAssertEqual(sink.events, [.unsupported(SessionLockReason.requiresWayland)])
        XCTAssertFalse(handle.isLocked)

        hub.connect {}
        _ = hub.pushLock(sink.callback)
        XCTAssertFalse(pump.pumpIfDetached(), "a connected event loop owns the hub")
        XCTAssertEqual(sink.events.count, 1)
        XCTAssertEqual(hub.drain().count, 1)
    }

    func testDisconnectedHandleUnlockIsANoOp() {
        let handle = SessionLockHandle.disconnected()
        XCTAssertFalse(handle.isLocked)
        handle.unlock()
        XCTAssertFalse(handle.isLocked)
    }

    #if !os(Linux)
    func testAppHandleLockSessionReportsUnsupportedOffWayland() {
        let app = AppHandle<Int>()
        let sink = SessionLockEventSink()
        let handle = app.lockSession(sink.callback)
        XCTAssertEqual(sink.events.count, 1)
        XCTAssertTrue(isUnsupported(sink.events.first))
        XCTAssertEqual(sink.events.first, .unsupported(SessionLockReason.requiresWayland))
        XCTAssertFalse(handle.isLocked)
        handle.unlock()
        app.unlockSession()
        XCTAssertTrue(SessionLockHub.shared.drain().isEmpty, "off-Linux never queues hub commands")
    }
    #endif

    func testWaylandSurfaceDefaultsToLayer() {
        XCTAssertEqual(WaylandSurface.default, .layer)
        XCTAssertNotEqual(WaylandSurface.sessionLock, .layer)
    }
}
