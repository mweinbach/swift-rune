import XCTest
@testable import Rune

/// Port of `crates/rune/src/platform/session_lock_machine_tests.rs` (upstream 918f497da).
final class Sync3355DesktopWaylandSessionLockMachineTests: XCTestCase {
    typealias M = SessionLockMachine

    private func step(_ state: inout M.State, _ event: M.Event) -> [M.Effect] {
        M.step(&state, event).array
    }

    private func isLocking(_ state: M.State, _ id: UInt64) -> Bool {
        if case .locking(let lockId, _) = state { return lockId == id }
        return false
    }

    func testFullLifecycleLockingLockedHotplugUnlockingIdle() {
        var state = M.State.default
        XCTAssertFalse(state.isActive)
        XCTAssertFalse(state.isLocked)

        // 1. Request lock
        XCTAssertEqual(step(&state, .requestLock(lockId: 1, supported: true)), [.createLock(lockId: 1)])
        XCTAssertTrue(isLocking(state, 1))
        XCTAssertTrue(state.isActive)
        XCTAssertFalse(state.isLocked)

        // 2. Attach primary output surface before `locked` and ack its first configure.
        XCTAssertEqual(
            step(&state, .attachSurface(outputId: 10, surfaceId: 100)),
            [.createLockSurface(lockId: 1, outputId: 10, surfaceId: 100)]
        )
        XCTAssertTrue(state.hasOutput(10))
        XCTAssertEqual(
            step(&state, .surfaceConfigured(surfaceId: 100, serial: 41, width: 1920, height: 1080)),
            [.ackConfigure(surfaceId: 100, serial: 41, width: 1920, height: 1080)]
        )
        XCTAssertEqual(
            state.surfaceForOutput(10),
            M.SurfaceEntry(
                outputId: 10, surfaceId: 100, configured: true, lastSerial: 41,
                size: M.Size(width: 1920, height: 1080)
            )
        )

        // 3. Compositor confirms lock.
        XCTAssertEqual(step(&state, .compositorLocked(lockId: 1)), [.emitLocked])
        XCTAssertTrue(state.isLocked)

        // 4. Hot-plug a second output while locked, attach and configure its lock surface.
        XCTAssertTrue(step(&state, .outputAdded(outputId: 20)).isEmpty)
        XCTAssertEqual(
            step(&state, .attachSurface(outputId: 20, surfaceId: 200)),
            [.createLockSurface(lockId: 1, outputId: 20, surfaceId: 200)]
        )
        XCTAssertEqual(
            step(&state, .surfaceConfigured(surfaceId: 200, serial: 55, width: 2560, height: 1440)),
            [.ackConfigure(surfaceId: 200, serial: 55, width: 2560, height: 1440)]
        )
        XCTAssertEqual(state.surfaces.count, 2)

        // 5. Unplug the second output while locked: its surface detaches and lock stays held.
        XCTAssertEqual(
            step(&state, .outputRemoved(outputId: 20)),
            [.detachOutputSurface(surfaceId: 200, outputId: 20)]
        )
        XCTAssertTrue(state.isLocked)
        XCTAssertFalse(state.hasOutput(20))
        XCTAssertTrue(state.hasOutput(10))

        // 6. Explicit unlock stops presenting, sends unlock_and_destroy, and sends sync.
        XCTAssertEqual(
            step(&state, .requestUnlock),
            [.stopPresenting(lockId: 1), .unlockAndDestroyLock(lockId: 1), .sendUnlockSync(lockId: 1)]
        )
        XCTAssertTrue(state.isUnlocking)
        XCTAssertFalse(state.isLocked)

        // 7. Configure arriving while unlocking is ignored (no ack/commit after unlock).
        XCTAssertTrue(step(&state, .surfaceConfigured(surfaceId: 100, serial: 42, width: 1920, height: 1080)).isEmpty)

        // 8. Sync roundtrip answers -> Idle + Unlocked.
        XCTAssertEqual(step(&state, .unlockSyncDone(lockId: 1)), [.emitUnlocked])
        XCTAssertEqual(state, .idle)
    }

    func testCompositorFinishedBeforeLockedDestroysWithoutUnlockingAndAllowsRetry() {
        var state = M.State.default
        _ = step(&state, .requestLock(lockId: 1, supported: true))
        _ = step(&state, .attachSurface(outputId: 7, surfaceId: 70))

        let effects = step(&state, .compositorFinished(lockId: 1))
        XCTAssertEqual(effects, [.stopPresenting(lockId: 1), .destroyUnheldLock(lockId: 1), .emitFinished])
        XCTAssertEqual(state, .finished(lockId: 1, refused: true))
        XCTAssertFalse(effects.contains { if case .unlockAndDestroyLock = $0 { return true }; return false })

        // Subsequent RequestLock starts a fresh lock cycle.
        XCTAssertEqual(step(&state, .requestLock(lockId: 2, supported: true)), [.createLock(lockId: 2)])
        XCTAssertTrue(isLocking(state, 2))
    }

    func testCompositorFinishedAfterLockedUsesUnlockAndDestroyNotDestroy() {
        var state = M.State.default
        _ = step(&state, .requestLock(lockId: 3, supported: true))
        _ = step(&state, .compositorLocked(lockId: 3))

        let effects = step(&state, .compositorFinished(lockId: 3))
        XCTAssertEqual(effects, [.stopPresenting(lockId: 3), .unlockAndDestroyLock(lockId: 3), .emitFinished])
        XCTAssertEqual(state, .finished(lockId: 3, refused: false))
        XCTAssertFalse(effects.contains { if case .destroyUnheldLock = $0 { return true }; return false })
    }

    func testDoubleLockGuardRejectsSecondRequestInLockingLockedAndUnlocking() {
        var state = M.State.default
        _ = step(&state, .requestLock(lockId: 1, supported: true))
        XCTAssertEqual(step(&state, .requestLock(lockId: 2, supported: true)), [.rejectDuplicate])
        XCTAssertEqual(state.lockId, 1)

        _ = step(&state, .compositorLocked(lockId: 1))
        XCTAssertEqual(step(&state, .requestLock(lockId: 3, supported: true)), [.rejectDuplicate])
        XCTAssertTrue(state.isLocked)

        _ = step(&state, .requestUnlock)
        XCTAssertEqual(step(&state, .requestLock(lockId: 4, supported: true)), [.rejectDuplicate])
        XCTAssertTrue(state.isUnlocking)
    }

    func testUnlockBeforeLockedIsIgnoredNeverSendingInvalidUnlock() {
        var state = M.State.default
        XCTAssertTrue(step(&state, .requestUnlock).isEmpty)

        _ = step(&state, .requestLock(lockId: 1, supported: true))
        XCTAssertTrue(step(&state, .requestUnlock).isEmpty)
        XCTAssertTrue(isLocking(state, 1))

        _ = step(&state, .compositorLocked(lockId: 1))
        _ = step(&state, .requestUnlock)
        XCTAssertTrue(step(&state, .requestUnlock).isEmpty)
    }

    func testDuplicateOutputAndNoActiveLockSurfacesAreRefused() {
        var state = M.State.default
        XCTAssertEqual(
            step(&state, .attachSurface(outputId: 1, surfaceId: 10)),
            [.rejectSurface(surfaceId: 10, reason: .noActiveLock)]
        )

        _ = step(&state, .requestLock(lockId: 1, supported: true))
        XCTAssertEqual(
            step(&state, .attachSurface(outputId: 1, surfaceId: 11)),
            [.createLockSurface(lockId: 1, outputId: 1, surfaceId: 11)]
        )
        XCTAssertEqual(
            step(&state, .attachSurface(outputId: 1, surfaceId: 12)),
            [.rejectSurface(surfaceId: 12, reason: .duplicateOutput)]
        )

        // Dropping the surface frees the output slot without unlocking the session.
        XCTAssertTrue(step(&state, .surfaceDropped(surfaceId: 11)).isEmpty)
        XCTAssertFalse(state.hasOutput(1))
        XCTAssertEqual(
            step(&state, .attachSurface(outputId: 1, surfaceId: 13)),
            [.createLockSurface(lockId: 1, outputId: 1, surfaceId: 13)]
        )
    }

    func testDroppingALockSurfaceWhileLockedLeavesTheSessionLocked() {
        var state = M.State.default
        _ = step(&state, .requestLock(lockId: 5, supported: true))
        _ = step(&state, .attachSurface(outputId: 2, surfaceId: 20))
        _ = step(&state, .compositorLocked(lockId: 5))

        XCTAssertTrue(step(&state, .surfaceDropped(surfaceId: 20)).isEmpty)
        XCTAssertTrue(state.isLocked)
        XCTAssertTrue(state.surfaces.isEmpty)
    }

    func testDuplicateSerialAndZeroDimensionConfigureAreIgnored() {
        var state = M.State.default
        _ = step(&state, .requestLock(lockId: 1, supported: true))
        _ = step(&state, .attachSurface(outputId: 1, surfaceId: 10))

        XCTAssertTrue(step(&state, .surfaceConfigured(surfaceId: 10, serial: 1, width: 0, height: 1080)).isEmpty)
        XCTAssertEqual(
            step(&state, .surfaceConfigured(surfaceId: 10, serial: 9, width: 1920, height: 1080)),
            [.ackConfigure(surfaceId: 10, serial: 9, width: 1920, height: 1080)]
        )
        XCTAssertTrue(step(&state, .surfaceConfigured(surfaceId: 10, serial: 9, width: 1920, height: 1080)).isEmpty)
    }

    func testConnectionFailureStopsPresentingAndReportsLostOwnershipWithoutWireRequests() {
        for enterLocked in [false, true] {
            var state = M.State.default
            _ = step(&state, .requestLock(lockId: 7, supported: true))
            if enterLocked {
                _ = step(&state, .compositorLocked(lockId: 7))
            }
            XCTAssertEqual(step(&state, .connectionFailed), [.stopPresenting(lockId: 7), .emitConnectionLost])
            XCTAssertEqual(state, .connectionLost)
            XCTAssertFalse(state.isActive)
            XCTAssertFalse(state.isLocked)
            XCTAssertNil(state.lockId)
            XCTAssertEqual(state.surfaces, [])
            XCTAssertEqual(step(&state, .requestLock(lockId: 8, supported: true)), [.emitConnectionLost])
            XCTAssertEqual(step(&state, .attachSurface(outputId: 10, surfaceId: 45)),
                           [.rejectSurface(surfaceId: 45, reason: .noActiveLock)])
        }
    }

    func testIdleFinishedAndAlreadyLostRememberFailureWithoutExtraDelivery() {
        for initial in [M.State.idle, .finished(lockId: 7, refused: true), .connectionLost] {
            var state = initial
            XCTAssertEqual(step(&state, .connectionFailed), [])
            XCTAssertEqual(state, .connectionLost)
            XCTAssertEqual(step(&state, .requestUnlock), [])
            XCTAssertEqual(step(&state, .requestLock(lockId: 7, supported: false)), [.emitConnectionLost])
            XCTAssertEqual(state, .connectionLost)
        }
    }

    func testLostUnlockCannotBeResurrectedByLateSync() {
        var state = M.State.unlocking(lockId: 8)
        XCTAssertEqual(step(&state, .connectionFailed), [.stopPresenting(lockId: 8), .emitConnectionLost])
        XCTAssertEqual(step(&state, .unlockSyncDone(lockId: 8)), [])
        XCTAssertEqual(state, .connectionLost)
    }

    func testUnsupportedRequestStaysIdleAndEmitsUnsupported() {
        var state = M.State.default
        XCTAssertEqual(step(&state, .requestLock(lockId: 1, supported: false)), [.emitUnsupported])
        XCTAssertEqual(state, .idle)
    }

    func testRepeatedLockUnlockCyclesLeaveNoStaleState() {
        var state = M.State.default
        for cycle in UInt64(1)...100 {
            XCTAssertEqual(step(&state, .requestLock(lockId: cycle, supported: true)), [.createLock(lockId: cycle)])
            _ = step(&state, .attachSurface(outputId: 1, surfaceId: cycle * 10))
            _ = step(&state, .surfaceConfigured(surfaceId: cycle * 10, serial: UInt32(cycle), width: 1920, height: 1080))
            _ = step(&state, .compositorLocked(lockId: cycle))
            _ = step(&state, .requestUnlock)
            _ = step(&state, .unlockSyncDone(lockId: cycle))
            XCTAssertEqual(state, .idle)
        }
    }
}
