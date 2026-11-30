import XCTest
import Foundation
import RuneMotion
@testable import Rune

final class UpstreamSync2971WindowPlatformTests: XCTestCase {

    // MARK: - #2956 (`c1d44950d`): System32 DLL cache key & process-wide lock-free cache

    func testSystemDllCacheKeyValidationAndAsciiLowercasing() {
        XCTAssertEqual(D3d11InteropPolicy.systemDllCacheKey("user32.dll"), "user32.dll")
        XCTAssertEqual(D3d11InteropPolicy.systemDllCacheKey("User32.DLL"), "user32.dll")
        XCTAssertEqual(D3d11InteropPolicy.systemDllCacheKey("D3D11.dll"), "d3d11.dll")
        XCTAssertEqual(D3d11InteropPolicy.systemDllCacheKey("POWRPROF.DLL"), "powrprof.dll")

        // Rejects empty, path separators, drive-letter colons, and interior NULs.
        XCTAssertNil(D3d11InteropPolicy.systemDllCacheKey(""))
        XCTAssertNil(D3d11InteropPolicy.systemDllCacheKey("sub\\user32.dll"))
        XCTAssertNil(D3d11InteropPolicy.systemDllCacheKey("sub/user32.dll"))
        XCTAssertNil(D3d11InteropPolicy.systemDllCacheKey("C:user32.dll"))
        XCTAssertNil(D3d11InteropPolicy.systemDllCacheKey("user32\0.dll"))
        XCTAssertFalse(D3d11InteropPolicy.isValidSystemDllName(""))
        XCTAssertFalse(D3d11InteropPolicy.isValidSystemDllName("C:\\Windows\\System32\\user32.dll"))
        XCTAssertTrue(D3d11InteropPolicy.isValidSystemDllName("uxtheme.dll"))
    }

    func testSystemDllCacheCachesCaseFoldedAndFreesRacingDuplicateOutsideLock() {
        let cache = SystemDllCache()
        var loads = 0
        var frees: [UInt] = []

        // Failed loads (nil or 0) are never cached.
        XCTAssertNil(cache.getOrLoad("missing.dll", load: { _ in loads += 1; return nil }, free: { frees.append($0) }))
        XCTAssertNil(cache.getOrLoad("zero.dll", load: { _ in loads += 1; return 0 }, free: { frees.append($0) }))
        XCTAssertEqual(loads, 2)
        XCTAssertTrue(frees.isEmpty)

        // Successful load is cached under case-folded key.
        let h1 = cache.getOrLoad("User32.DLL", load: { _ in loads += 1; return 0x1001 }, free: { frees.append($0) })
        let h2 = cache.getOrLoad("user32.dll", load: { _ in loads += 1; return 0x1002 }, free: { frees.append($0) })
        XCTAssertEqual(h1, 0x1001)
        XCTAssertEqual(h2, 0x1001)
        XCTAssertEqual(loads, 3)
        XCTAssertTrue(frees.isEmpty)

        // Re-entrant / racing load runs outside lock; losing handle is freed outside lock and winner returned.
        var reentered = false
        let winner = cache.getOrLoad(
            "dcomp.dll",
            load: { name in
                if !reentered {
                    reentered = true
                    // Simulate another thread winning the cache slot while we are inside LoadLibraryExW.
                    let inner = cache.getOrLoad(name.uppercased(), load: { _ in 0x2001 }, free: { frees.append($0) })
                    XCTAssertEqual(inner, 0x2001)
                    return 0x2002
                }
                return 0x2003
            },
            free: { frees.append($0) }
        )
        XCTAssertEqual(winner, 0x2001)
        XCTAssertEqual(frees, [0x2002])
    }

    // MARK: - #2957 (`6f676b65d`): DirectComposition Handover teardown order & best-effort continuation

    func testDcompHandoverTeardownRunsAllStepsInOrderEvenAfterErrors() {
        struct FakeComError: Error {}
        var steps: [String] = []
        Win32DcompHandover.teardownWith(
            clearContent: { steps.append("setContent(None)"); return .failure(FakeComError()) },
            removeVisuals: { steps.append("removeAllVisuals"); return .success(()) },
            clearRoot: { steps.append("setRoot(None)"); return .failure(FakeComError()) },
            commit: { steps.append("commit"); return .success(()) }
        )
        XCTAssertEqual(steps, ["setContent(None)", "removeAllVisuals", "setRoot(None)", "commit"])
    }

    // MARK: - #2960 (`b64951682`): XIM IME op sequencing & refocus

    func testImeOpsSkipsRedundantDisableWhenEnablingFromDisabledAndPreservesResetWhenActive() {
        let cursor: [Float] = [12, 24, 2, 18]

        // 1. Enabling from disabled skips redundant setAllowed(false).
        let enableFromOff = LayerShellTextInput.imeOps(
            wasEnabled: false,
            step: .init(setAllowed: true, cancel: false, setPurpose: .normal, cursorArea: cursor)
        )
        XCTAssertEqual(enableFromOff, [.setPurpose(.normal), .setAllowed(true), .setCursorArea(cursor)])

        // 2. Resetting while already enabled keeps the false -> true cycle.
        let resetWhileOn = LayerShellTextInput.imeOps(
            wasEnabled: true,
            step: .init(setAllowed: true, cancel: false, setPurpose: .password, cursorArea: cursor)
        )
        XCTAssertEqual(resetWhileOn, [.setAllowed(false), .setPurpose(.password), .setAllowed(true), .setCursorArea(cursor)])

        // 3. Updating while already enabled without reset does not toggle allowed.
        let updateWhileOn = LayerShellTextInput.imeOps(
            wasEnabled: true,
            step: .init(setAllowed: nil, cancel: false, setPurpose: .normal, cursorArea: cursor)
        )
        XCTAssertEqual(updateWhileOn, [.setPurpose(.normal), .setCursorArea(cursor)])

        // 4. Disabling emits setAllowed(false) (and cancel if requested).
        XCTAssertEqual(
            LayerShellTextInput.imeOps(wasEnabled: true, step: .init(setAllowed: false, cancel: true)),
            [.cancel, .setAllowed(false)]
        )
        XCTAssertEqual(LayerShellTextInput.imeOps(wasEnabled: true, step: .init()), [])
    }

    // MARK: - #2962 (`f14092b41`): Drop target guard_com error containment

    func testDropTargetGuardEffectWritesNoneAndPreservesActiveSession() {
        struct ReentrancyError: Error {}
        var session = Win32DropSession.SessionMachine<String>()
        let (attempt, _) = session.beginEnter()
        XCTAssertTrue(session.commitEnter(.init(
            attempt: attempt, data: "drop.txt", files: true, pt: (4, 5),
            allowed: Win32DropSession.effectCopy | Win32DropSession.effectMove,
            chosen: Win32DropSession.effectCopy
        )))

        var effect: UInt32 = Win32DropSession.effectCopy | Win32DropSession.effectMove
        let ok = Win32DropTargetComGuard.guardEffect(&effect) {
            throw ReentrancyError()
        }
        XCTAssertFalse(ok)
        XCTAssertEqual(effect, Win32DropSession.effectNone)
        // Session remained intact without being corrupted or cleared.
        XCTAssertEqual(session.finishHelperEnter(attempt: attempt, ok: true), .activated)
    }

    // MARK: - r574 (`419e0c3a5`): GPU create order, shared device retire, Wayland outputs, Android AttachGuard, macOS drop

    func testGpuCreateOrderAndSharedDeviceRetirementPredicate() {
        XCTAssertTrue(WindowCreateStage.isValidGpuCreateOrder(WindowCreateStage.gpuSequence))

        // Swapping announceCreated before syncWindowBackdrop violates pre-announcement ordering.
        var bad = WindowCreateStage.gpuSequence
        bad.swapAt(WindowCreateStage.syncWindowBackdrop.rawValue, WindowCreateStage.announceCreated.rawValue)
        XCTAssertFalse(WindowCreateStage.isValidGpuCreateOrder(bad))

        // Shared GPU device retirement only polls when other strong owners survive Renderer drop.
        XCTAssertFalse(GpuRetireState.shouldRetireSharedDevice(strongCount: 0))
        XCTAssertFalse(GpuRetireState.shouldRetireSharedDevice(strongCount: 1))
        XCTAssertTrue(GpuRetireState.shouldRetireSharedDevice(strongCount: 2))
    }

    func testWaylandOutputRegistryKeepsReleasedEntryAcrossProtocolIdRebind() {
        let registry = LayerShellOutputRegistry()
        registry.bind(globalName: 101, protoId: 7)
        XCTAssertEqual(registry.protocolId(for: 101), 7)

        // Hot-unplug removes global 101 and records (protoId: 7, name: 101).
        XCTAssertEqual(registry.globalRemove(globalName: 101), 7)
        XCTAssertNil(registry.protocolId(for: 101))

        // Rebinding a new global 202 that reuses client protocol ID 7 must NOT forget 101.
        registry.bind(globalName: 202, protoId: 7)
        XCTAssertEqual(registry.protocolId(for: 202), 7)
        XCTAssertEqual(registry.releasedOutputs.lookup(protoId: 7), 101)
    }

    func testAndroidAttachGuardRollsBackMachineStateAndGatesScheduleFrame() {
        let coordinator = AndroidHostCoordinator()
        // Before attach, frame scheduling is ignored while detached.
        XCTAssertEqual(coordinator.handle(.frame), [])
        XCTAssertEqual(coordinator.scheduledFrames, 0)

        // Failed surface attach must roll back machineState to detached and gate subsequent scheduleFrame.
        coordinator.attachConfigure = { _ in .failure(AndroidSurfaceError("EGL surface rejected")) }
        _ = coordinator.handle(.resumed)
        _ = coordinator.handle(.surfaceCreated(widthPx: 1080, heightPx: 2400, scale: 3.0, dark: true))
        XCTAssertFalse(coordinator.machineState.isAttached)
        XCTAssertFalse(coordinator.surface.isAttached)
        XCTAssertEqual(coordinator.scheduledFrames, 0, "failed attach must not leave a scheduled frame against a detached surface")
    }

    #if os(macOS)
    @MainActor
    func testMacOSDropExpectedPromiseCountAndOffMainReleaseBox() {
        XCTAssertEqual(MacOSDropReader.expectedPromiseFiles(namesCount: 1, typesCount: 4), 1)
        XCTAssertEqual(MacOSDropReader.expectedPromiseFiles(namesCount: 3, typesCount: 1), 3)
        XCTAssertEqual(MacOSDropReader.expectedPromiseFiles(namesCount: 0, typesCount: 2), 2)
        XCTAssertEqual(MacOSDropReader.expectedPromiseFiles(namesCount: 0, typesCount: 0), 1)

        final class DeinitProbe: @unchecked Sendable {
            let onDeinit: @Sendable (Bool) -> Void
            init(_ onDeinit: @escaping @Sendable (Bool) -> Void) { self.onDeinit = onDeinit }
            deinit { onDeinit(Thread.isMainThread) }
        }

        let lock = NSLock()
        nonisolated(unsafe) var deinitCalled = false
        nonisolated(unsafe) var wasMainThread = false

        let droppedOnBg = DispatchSemaphore(value: 0)
        // Construct and drop the box exclusively on a background queue so its deinit runs off-main
        // and hops final release of `DeinitProbe` onto the main thread.
        DispatchQueue.global(qos: .userInitiated).async {
            autoreleasepool {
                let box = MacOSDropReader.MainThreadReleaseBox([
                    DeinitProbe { onMain in
                        lock.withLock {
                            deinitCalled = true
                            wasMainThread = onMain
                        }
                    }
                ])
                withExtendedLifetime(box) {}
            }
            droppedOnBg.signal()
        }
        XCTAssertEqual(droppedOnBg.wait(timeout: .now() + 2.0), .success)

        // Spin the main run loop briefly so the hopped main-queue release executes.
        let deadline = Date().addingTimeInterval(2.0)
        while !lock.withLock({ deinitCalled }) && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(lock.withLock { deinitCalled }, "MainThreadReleaseBox must release its payload")
        XCTAssertTrue(lock.withLock { wasMainThread }, "Off-main drop must hop final release onto main thread")
    }
    #endif

    // MARK: - #2968 (`6fc63df0f`): Atomic WakeGate coalescing (all tests from wake_tests.rs)

    func testWakeGateBurstOf1000ConcurrentWakesEmitsExactlyOneEvent() {
        let gate = WakeGate()
        let countLock = NSLock()
        nonisolated(unsafe) var sent = 0
        let waker = gate.waker {
            countLock.withLock { sent += 1 }
            return true
        }

        let threads = 8
        let perThread = 125
        XCTAssertEqual(threads * perThread, 1_000)

        let ready = DispatchSemaphore(value: 0)
        let go = DispatchSemaphore(value: 0)
        let group = DispatchGroup()
        for _ in 0..<threads {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                ready.signal()
                go.wait()
                for _ in 0..<perThread {
                    waker.wake()
                }
                group.leave()
            }
        }
        for _ in 0..<threads { ready.wait() }
        for _ in 0..<threads { go.signal() }
        XCTAssertEqual(group.wait(timeout: .now() + 10.0), .success)

        XCTAssertTrue(gate.isPending, "pending flag must remain set until consumer clears it")
        XCTAssertEqual(countLock.withLock { sent }, 1, "1,000 concurrent wakes must emit exactly one wake event")
    }

    func testWakeGateClearBeforeDrainRearmsForFreshWake() {
        let gate = WakeGate()
        let countLock = NSLock()
        nonisolated(unsafe) var sent = 0
        let wakerA = gate.waker { countLock.withLock { sent += 1 }; return true }
        let wakerB = gate.waker { countLock.withLock { sent += 1 }; return true }

        XCTAssertFalse(gate.isPending)

        wakerA.wake()
        wakerB.wake()
        wakerA.wake()
        XCTAssertTrue(gate.isPending)
        XCTAssertEqual(countLock.withLock { sent }, 1)

        gate.clear()
        XCTAssertFalse(gate.isPending)

        wakerB.wake()
        XCTAssertTrue(gate.isPending)
        XCTAssertEqual(countLock.withLock { sent }, 2)

        for _ in 0..<64 {
            wakerA.wake()
            wakerB.wake()
        }
        XCTAssertEqual(countLock.withLock { sent }, 2)

        gate.clear()
        XCTAssertFalse(gate.isPending)
        wakerA.wake()
        XCTAssertEqual(countLock.withLock { sent }, 3)
    }

    func testWakeGateFailedSendResetsPendingFlagSoRetrySucceeds() {
        let gate = WakeGate()
        let stateLock = NSLock()
        nonisolated(unsafe) var allowSend = false
        nonisolated(unsafe) var attempts = 0
        nonisolated(unsafe) var delivered = 0

        let waker = gate.waker {
            stateLock.withLock {
                attempts += 1
                if allowSend {
                    delivered += 1
                    return true
                }
                return false
            }
        }

        waker.wake()
        XCTAssertEqual(stateLock.withLock { attempts }, 1)
        XCTAssertEqual(stateLock.withLock { delivered }, 0)
        XCTAssertFalse(gate.isPending, "failed send must clear pending flag")

        waker.wake()
        XCTAssertEqual(stateLock.withLock { attempts }, 2)
        XCTAssertEqual(stateLock.withLock { delivered }, 0)
        XCTAssertFalse(gate.isPending)

        stateLock.withLock { allowSend = true }
        waker.wake()
        waker.wake()
        waker.wake()
        XCTAssertEqual(stateLock.withLock { attempts }, 3)
        XCTAssertEqual(stateLock.withLock { delivered }, 1)
        XCTAssertTrue(gate.isPending)
    }

    func testWakeGateConcurrentProducerConsumerStressLosesZeroWakes() {
        let producersCount = 4
        let itemsPerProducer: UInt64 = 5_000
        let totalItems: UInt64 = UInt64(producersCount) * itemsPerProducer
        let expectedSum: UInt64 = totalItems * (totalItems + 1) / 2

        let gate = WakeGate()
        let queueLock = NSLock()
        nonisolated(unsafe) var queue: [UInt64] = []
        let sentLock = NSLock()
        nonisolated(unsafe) var sent = 0
        let signal = DispatchSemaphore(value: 0)

        let waker = gate.waker {
            sentLock.withLock { sent += 1 }
            signal.signal()
            return true
        }

        let startReady = DispatchSemaphore(value: 0)
        let startGo = DispatchSemaphore(value: 0)
        let consumerDone = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var drainedCount: UInt64 = 0
        nonisolated(unsafe) var drainedSum: UInt64 = 0
        nonisolated(unsafe) var timedOut = false

        DispatchQueue.global(qos: .userInitiated).async {
            startReady.signal()
            startGo.wait()
            while drainedCount < totalItems {
                if signal.wait(timeout: .now() + 10.0) != .success {
                    timedOut = true
                    break
                }
                // Critical ordering: clear pending BEFORE draining the queue.
                gate.clear()
                let batch: [UInt64] = queueLock.withLock {
                    let b = queue
                    queue.removeAll(keepingCapacity: true)
                    return b
                }
                drainedCount += UInt64(batch.count)
                for item in batch { drainedSum += item }
            }
            // Drain any trailing wake that raced with the last batch.
            while signal.wait(timeout: .now()) == .success {
                gate.clear()
                let batch: [UInt64] = queueLock.withLock {
                    let b = queue
                    queue.removeAll(keepingCapacity: true)
                    return b
                }
                drainedCount += UInt64(batch.count)
                for item in batch { drainedSum += item }
            }
            consumerDone.signal()
        }

        let prodGroup = DispatchGroup()
        for p in 0..<producersCount {
            prodGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                startReady.signal()
                startGo.wait()
                let base = UInt64(p) * itemsPerProducer
                for i in 1...itemsPerProducer {
                    queueLock.withLock { queue.append(base + i) }
                    waker.wake()
                }
                prodGroup.leave()
            }
        }

        for _ in 0..<(producersCount + 1) { startReady.wait() }
        for _ in 0..<(producersCount + 1) { startGo.signal() }

        XCTAssertEqual(prodGroup.wait(timeout: .now() + 15.0), .success)
        XCTAssertEqual(consumerDone.wait(timeout: .now() + 15.0), .success)
        XCTAssertFalse(timedOut, "lost wake: consumer timed out waiting for remaining items")
        XCTAssertEqual(drainedCount, totalItems)
        XCTAssertEqual(drainedSum, expectedSum)
        XCTAssertTrue(queueLock.withLock { queue.isEmpty })
        XCTAssertFalse(gate.isPending)
        XCTAssertLessThan(sentLock.withLock { sent }, Int(totalItems))
    }

    func testAppSharedBurstCoalescesThroughWakeGateAndRearms() {
        let gate = WakeGate()
        let countLock = NSLock()
        nonisolated(unsafe) var sent = 0
        let waker = gate.waker {
            countLock.withLock { sent += 1 }
            return true
        }

        let shared = AppShared<Int>()
        shared.connect(waker)
        XCTAssertEqual(countLock.withLock { sent }, 1, "connect emits the initial wake")

        for _ in 0..<1_000 {
            shared.wake()
        }
        XCTAssertEqual(countLock.withLock { sent }, 1, "1,000 AppShared.wake calls before drain coalesce into one wake")
        XCTAssertTrue(gate.isPending)

        gate.clear()
        _ = shared.take()
        XCTAssertFalse(gate.isPending)

        shared.wake()
        XCTAssertEqual(countLock.withLock { sent }, 2, "next wake after clear emits a fresh event")
        XCTAssertTrue(gate.isPending)
    }

    func testOverlayWakeGateCoalescesUpdateBurstAndRearms() {
        let gate = WakeGate()
        let countLock = NSLock()
        nonisolated(unsafe) var sent = 0

        let spec = OverlaySpec<Int>(name: "wake-coalesce", size: Vec2(40, 20), makeState: { 0 }, view: { _, _ in el() })
        let handle = OverlayHandle(spec: spec)
        handle.runtime.waker.setCallback(gate.makeCallback {
            countLock.withLock { sent += 1 }
            return true
        })

        // Initial connect wake + 1,000 waker calls before drain coalesce into one wake.
        handle.runtime.waker.wake()
        XCTAssertEqual(countLock.withLock { sent }, 1)
        for _ in 0..<1_000 {
            handle.runtime.waker.wake()
        }
        XCTAssertEqual(countLock.withLock { sent }, 1, "1,000 overlay waker calls before drain must coalesce onto one wake")
        XCTAssertTrue(gate.isPending)

        // Consumer clears gate before syncing; next wake posts a fresh event.
        gate.clear()
        XCTAssertFalse(gate.isPending)
        handle.runtime.waker.wake()
        XCTAssertEqual(countLock.withLock { sent }, 2)
        XCTAssertTrue(gate.isPending)
    }

    // MARK: - #2970 (`2ce566a0a`): WindowsWindowOptions.compositionTopmost & symmetric onWindowReleased

    func testWindowsWindowOptionsCompositionTopmostDefaultsFalseAndForwards() {
        let defaults = WindowsWindowOptions.default
        XCTAssertFalse(defaults.compositionTopmost)

        let enabled = WindowsWindowOptions.default.compositionTopmost(true)
        XCTAssertTrue(enabled.compositionTopmost)
        XCTAssertFalse(enabled.compositionTopmost(false).compositionTopmost)

        let configured = WindowOptions(transparent: true).windows(enabled)
        XCTAssertTrue(configured.windows.compositionTopmost)

        let appSpec = AppSpec<Int>(title: "Shell", size: Vec2(320, 200), state: 0, view: { _, _ in el() })
        let app = App<Int>(title: "Shell", size: Vec2(320, 200), state: 0, view: { _, _ in el() }).configuredOptions(configured)
        XCTAssertTrue(app.windowsWindowValue.compositionTopmost)

        let viaWindowSpec = AppWindowSpec(key: "dock", app: appSpec)
            .windowsWindow(enabled)
            .onWindow { _ in }
            .onWindowReleased { _ in }
        XCTAssertTrue(viaWindowSpec.windowsWindow.compositionTopmost)
        XCTAssertNotNil(viaWindowSpec.onWindow)
        XCTAssertNotNil(viaWindowSpec.onWindowReleased)

        let forwarded = AppWindowSpec(app: app.onWindow { _ in }.onWindowReleased { _ in })
        XCTAssertTrue(forwarded.windowsWindow.compositionTopmost)
        XCTAssertNotNil(forwarded.onWindow)
        XCTAssertNotNil(forwarded.onWindowReleased)
    }

    func testDcompHandoverPlanSelectsTopmostOnlyForTransparentDxgiFromVisual() {
        let visual = Dx12SwapchainKind.dxgiFromVisual
        let hwnd = Dx12SwapchainKind.dxgiFromHwnd

        // Transparent + compositionTopmost claims topmost = true even without windows-system-material.
        XCTAssertEqual(
            Win32DcompHandover.plan(
                transparent: true, launcher: false, resizeSyncEnabled: false,
                compositionTopmost: true, windowsSystemMaterialFeature: false, swapchainKind: visual
            ),
            .create(topmost: true)
        )
        XCTAssertEqual(
            Win32DcompHandover.plan(
                transparent: true, launcher: true, resizeSyncEnabled: false,
                compositionTopmost: true, windowsSystemMaterialFeature: true, swapchainKind: visual
            ),
            .create(topmost: true)
        )
        // Opaque windows ignore compositionTopmost.
        XCTAssertEqual(
            Win32DcompHandover.plan(
                transparent: false, launcher: false, resizeSyncEnabled: false,
                compositionTopmost: true, windowsSystemMaterialFeature: false, swapchainKind: visual
            ),
            .none
        )
        XCTAssertEqual(
            Win32DcompHandover.plan(
                transparent: false, launcher: false, resizeSyncEnabled: true,
                compositionTopmost: true, windowsSystemMaterialFeature: false, swapchainKind: visual
            ),
            .create(topmost: false)
        )
        // Default compositionTopmost = false preserves existing behavior.
        XCTAssertEqual(
            Win32DcompHandover.plan(
                transparent: true, launcher: false, resizeSyncEnabled: false,
                compositionTopmost: false, windowsSystemMaterialFeature: false, swapchainKind: visual
            ),
            .none
        )
        XCTAssertEqual(
            Win32DcompHandover.plan(
                transparent: true, launcher: false, resizeSyncEnabled: false,
                compositionTopmost: false, windowsSystemMaterialFeature: true, swapchainKind: visual
            ),
            .create(topmost: false)
        )
        // Non-DirectComposition swap chain never creates a Handover.
        XCTAssertEqual(
            Win32DcompHandover.plan(
                transparent: true, launcher: false, resizeSyncEnabled: true,
                compositionTopmost: true, windowsSystemMaterialFeature: true, swapchainKind: hwnd
            ),
            .none
        )
    }

    func testCompositionTopmostDisablesWindowsSystemMaterialsWithZeroSeamCalls() {
        struct RecordingSeam: WindowsMaterialSeam {
            var calls: [String] = []
            mutating func probeHost() -> WindowsHostAvailability { calls.append("probeHost"); return .available(build: 22621) }
            mutating func setHandoverTopmost(hwnd: Int, topmost: Bool) -> Result<Void, WindowsMaterialError> { calls.append("setHandoverTopmost"); return .success(()) }
            mutating func setHostBackdropBrush(hwnd: Int, enabled: Bool) -> Result<Void, WindowsMaterialError> { calls.append("setHostBackdropBrush"); return .success(()) }
            mutating func createTarget(hwnd: Int) -> Result<Void, WindowsMaterialError> { calls.append("createTarget"); return .success(()) }
            mutating func destroyTarget() { calls.append("destroyTarget") }
            mutating func createVisual(slotId: Int) -> Result<Void, WindowsMaterialError> { calls.append("createVisual"); return .success(()) }
            mutating func updateVisual(slotId: Int, spec: WindowsVisualSpec) -> Result<Void, WindowsMaterialError> { calls.append("updateVisual"); return .success(()) }
            mutating func hideVisual(slotId: Int) -> Result<Void, WindowsMaterialError> { calls.append("hideVisual"); return .success(()) }
            mutating func removeVisual(slotId: Int) { calls.append("removeVisual") }
            mutating func commit() -> Result<Void, WindowsMaterialError> { calls.append("commit"); return .success(()) }
        }

        let base = WindowsMaterialInputs()
        XCTAssertTrue(isWindowsMaterialEligible(base))
        let topmostInputs = WindowsMaterialInputs(compositionTopmost: true)
        XCTAssertFalse(isWindowsMaterialEligible(topmostInputs))

        let ctrl = WindowsMaterialController(mode: .auto)
        var seam = RecordingSeam()
        XCTAssertFalse(ctrl.update(hwnd: 0x2000, inputs: topmostInputs, found: true, seam: &seam))
        XCTAssertFalse(ctrl.isNative)
        XCTAssertTrue(seam.calls.isEmpty, "compositionTopmost must not touch Handover, WinRT target, or DWM: \(seam.calls)")

        ctrl.teardown(seam: &seam)
        ctrl.onDeviceLoss(seam: &seam)
        XCTAssertTrue(seam.calls.isEmpty, "teardown and deviceLoss must leave caller-owned topmost target untouched")
    }

    func testWindowHooksFireOnWindowReleasedSymmetricallyOneToOneWithOnWindow() {
        var events: [String] = []
        var hooks = WindowHooks(
            onCreated: { events.append("created:\($0.key)") },
            onWindow: { events.append("window:\($0.key)") },
            onWindowReleased: { events.append("released:\($0.key)") },
            onReady: { events.append("ready:\($0.key)") }
        )
        let handle = WindowHandle(key: "shell")

        // Releasing before any creation fires nothing.
        hooks.release(handle, hasWindow: true)
        XCTAssertTrue(events.isEmpty)

        // First creation -> ready -> release; hasWindow: false does not fire; double release is idempotent.
        hooks.announce(handle)
        hooks.runReady(handle)
        hooks.release(handle, hasWindow: false)
        XCTAssertEqual(events.count, 3)
        hooks.release(handle, hasWindow: true)
        hooks.release(handle, hasWindow: true)

        // Recreation -> onCreated does not re-run; onWindow and onWindowReleased stay 1:1.
        hooks.announce(handle)
        hooks.release(handle, hasWindow: true)

        XCTAssertEqual(events, [
            "created:shell",
            "window:shell",
            "ready:shell",
            "released:shell",
            "window:shell",
            "released:shell",
        ])

        // Works when only onWindowReleased is registered.
        var releasedCount = 0
        var onlyReleased = WindowHooks(onWindowReleased: { _ in releasedCount += 1 })
        onlyReleased.announce(handle)
        onlyReleased.release(handle, hasWindow: true)
        onlyReleased.release(handle, hasWindow: true)
        XCTAssertEqual(releasedCount, 1)
    }

    func testAndroidPageStackFiresOnWindowAndOnWindowReleasedSymmetrically() {
        var events: [String] = []
        let mainSpec = AppSpec<Int>(title: "Main", size: Vec2(400, 800), state: 0, view: { _, _ in el() })
        let prefsSpec = AppSpec<Int>(title: "Prefs", size: Vec2(400, 800), state: 0, view: { _, _ in el() })

        let mainWindow = AppWindowSpec(key: "main", app: mainSpec)
        let prefsWindow = AppWindowSpec(key: "prefs", app: prefsSpec)
            .onCreated { _ in events.append("prefs:created") }
            .onWindow { _ in events.append("prefs:window") }
            .onWindowReleased { _ in events.append("prefs:released") }
            .onReady { _ in events.append("prefs:ready") }

        let env = AndroidStackEnv(viewport: Vec2(400, 800), scale: 2.0, dark: true)
        let stack = AndroidPageStack(waker: Waker(), env: env)
        _ = stack.openPage(mainWindow)
        let handle = stack.openPage(prefsWindow)
        XCTAssertEqual(handle.key, "prefs")
        // Render / pump so top page announces and draws.
        _ = stack.stepTopFrame(dt: 0.016)
        // Pop via back button -> closes prefs and fires onWindowReleased.
        _ = stack.handleBack()

        XCTAssertTrue(events.contains("prefs:created"))
        XCTAssertTrue(events.contains("prefs:window"))
        XCTAssertTrue(events.contains("prefs:released"))
        if let winIdx = events.firstIndex(of: "prefs:window"),
           let relIdx = events.firstIndex(of: "prefs:released") {
            XCTAssertLessThan(winIdx, relIdx)
        }
    }

    func testWebAppValidationRejectsOnWindowReleasedAlongsideOnWindow() {
        let base = App<Int>(title: "Web", size: Vec2(320, 200), state: 0, view: { _, _ in el() })
        XCTAssertNoThrow(try WebAppValidation.validate(base))
        XCTAssertThrowsError(try WebAppValidation.validate(base.onWindow { _ in }))
        XCTAssertThrowsError(try WebAppValidation.validate(base.onWindowReleased { _ in }))
        XCTAssertThrowsError(try WebAppValidation.validate(base.windowless()))
    }

    // MARK: - #2971 (`45e237552`): Zero-sized surface configure/acquire & stale config sync

    func testValidateSurfaceConfigSizeRejectsZeroDimensionsAsRefused() {
        for (w, h) in [(UInt32(0), UInt32(0)), (0, 600), (800, 0)] {
            let result = validateSurfaceConfigSize(width: w, height: h)
            guard case .failure(let err) = result else {
                XCTFail("\(w)x\(h) must fail validation")
                continue
            }
            XCTAssertEqual(err.kind, .refused)
            XCTAssertTrue(err.message.contains("\(w)x\(h)"), "message must name dims: \(err.message)")
            XCTAssertTrue(err.message.contains("zero width or height"), "message must explain zero dim: \(err.message)")
        }
        if case .failure(let err) = validateSurfaceConfigSize(width: 800, height: 600) {
            XCTFail("800x600 must pass validation, got \(err)")
        }
    }

    func testAcquireSurfaceCheckedSkipsZeroSizedSurfaceAsOccludedAndRecoversOnNonZero() {
        let meter = SurfaceMeter(name: "zero-size")
        var getCalls = 0
        var configureCalls = 0

        for (w, h) in [(UInt32(0), UInt32(0)), (0, 480), (640, 0)] {
            let res: Result<String, WindowMissed> = acquireSurfaceCheckedWith(
                gpuLost: false,
                width: w,
                height: h,
                configured: true,
                reconfigures: 1,
                meter: meter,
                occluded: false,
                getTexture: { getCalls += 1; return .success("frame") },
                reconfigure: { configureCalls += 1; return .success(()) }
            )
            XCTAssertEqual(res, .failure(.occluded), "\(w)x\(h) must skip as .occluded")
        }
        XCTAssertEqual(getCalls, 0, "zero-sized acquire must never call getTexture")
        XCTAssertEqual(configureCalls, 0, "zero-sized acquire must never trigger reconfigure")
        let totals = meter.totalsSnapshot()
        XCTAssertEqual(totals.occluded, 3)
        XCTAssertEqual(totals.outdated, 0, "zero-sized acquire must not count as outdated/unconfigured")

        // Once dimensions return to non-zero, acquisition succeeds cleanly on the first attempt.
        let validRes: Result<String, WindowMissed> = acquireSurfaceCheckedWith(
            gpuLost: false,
            width: 640,
            height: 480,
            configured: true,
            reconfigures: 1,
            meter: meter,
            occluded: false,
            getTexture: { getCalls += 1; return .success("frame") },
            reconfigure: { configureCalls += 1; return .success(()) }
        )
        XCTAssertEqual(validRes, .success("frame"))
        XCTAssertEqual(getCalls, 1)
        XCTAssertEqual(configureCalls, 0)
    }

    func testPrepareWindowAcquireGuardsMinimizedZeroSizeAndStaleConfig() {
        let maxDim: UInt32 = 16_384
        // Minimized always skips as occluded even if innerSize is non-zero.
        XCTAssertEqual(prepareWindowAcquire(minimized: true, innerSize: (800, 600), configSize: (800, 600), surfaceOk: true, maxDim: maxDim), .skipOccluded)
        XCTAssertEqual(prepareWindowAcquire(minimized: true, innerSize: (0, 0), configSize: (800, 600), surfaceOk: true, maxDim: maxDim), .skipOccluded)
        // Any zero edge in innerSize skips as occluded without reconfiguring.
        XCTAssertEqual(prepareWindowAcquire(minimized: false, innerSize: (0, 0), configSize: (800, 600), surfaceOk: true, maxDim: maxDim), .skipOccluded)
        XCTAssertEqual(prepareWindowAcquire(minimized: false, innerSize: (0, 600), configSize: (800, 600), surfaceOk: true, maxDim: maxDim), .skipOccluded)
        XCTAssertEqual(prepareWindowAcquire(minimized: false, innerSize: (800, 0), configSize: (800, 600), surfaceOk: true, maxDim: maxDim), .skipOccluded)
        // Stale config size relative to valid non-zero innerSize triggers reconfigure.
        XCTAssertEqual(prepareWindowAcquire(minimized: false, innerSize: (1280, 720), configSize: (800, 600), surfaceOk: true, maxDim: maxDim), .reconfigure(1280, 720))
        XCTAssertEqual(prepareWindowAcquire(minimized: false, innerSize: (800, 600), configSize: (0, 0), surfaceOk: true, maxDim: maxDim), .reconfigure(800, 600))
        // Matching size proceeds directly.
        XCTAssertEqual(prepareWindowAcquire(minimized: false, innerSize: (800, 600), configSize: (800, 600), surfaceOk: true, maxDim: maxDim), .ready)
        // Wrapped negative Windows client extents (> maxDim) keep the previous valid config size.
        XCTAssertEqual(prepareWindowAcquire(minimized: false, innerSize: (65_527, 600), configSize: (800, 600), surfaceOk: true, maxDim: maxDim), .ready)
        // An already-unconfigured surface never attempts an inline resize reconfigure.
        XCTAssertEqual(prepareWindowAcquire(minimized: false, innerSize: (1280, 720), configSize: (800, 600), surfaceOk: false, maxDim: maxDim), .ready)
    }

    func testWindowAcquireMinimizeRestoreSyncsStaleSizeAndPreservesSystemCover() {
        var life = WindowLife.unopened
        XCTAssertTrue(life.show())
        var backoff = WindowBackoff()
        let now: Double = 10.0
        var minimized = false
        var innerSize: (UInt32, UInt32) = (800, 600)
        var configSize: (UInt32, UInt32) = (800, 600)
        var surfaceOk = true
        var reconfigureSucceeds = true
        var configureCalls = 0
        var acquireCalls = 0

        func runStep() -> Bool {
            guard life.isUncovered && !backoff.waiting(now: now) else { return false }
            switch prepareWindowAcquire(minimized: minimized, innerSize: innerSize, configSize: configSize, surfaceOk: surfaceOk) {
            case .skipOccluded:
                _ = life.cover(.surface, on: true)
                _ = backoff.step(.missed(.occluded, paced: false, now: now))
                return false
            case .reconfigure(let w, let h):
                configureCalls += 1
                configSize = (w, h)
                if !reconfigureSucceeds {
                    surfaceOk = false
                    _ = backoff.step(.missed(.unconfigured, paced: false, now: now))
                    return false
                }
            case .ready:
                break
            }
            guard surfaceOk else { return false }
            acquireCalls += 1
            _ = backoff.step(.presented)
            return true
        }

        // 1. Healthy steady-state draws without extra reconfigures.
        XCTAssertTrue(runStep())
        XCTAssertEqual(configureCalls, 0)
        XCTAssertEqual(acquireCalls, 1)

        // 2. Minimizing / 0x0 skips cleanly without invalidating surfaceOk.
        minimized = true
        innerSize = (0, 0)
        XCTAssertFalse(runStep())
        XCTAssertEqual(configureCalls, 0)
        XCTAssertEqual(acquireCalls, 1)
        XCTAssertTrue(surfaceOk)
        XCTAssertTrue(life.isCoveredBy(.surface))
        XCTAssertTrue(backoff.waiting(now: now))

        // Zero-size resize while minimized must not clear .surface cover or backoff.
        XCTAssertFalse(clearSurfaceCoverOnResize(life: &life, backoff: &backoff, size: (0, 0), minimized: true))
        XCTAssertTrue(life.isCoveredBy(.surface))

        // 3. Restore with non-zero resize clears .surface + backoff, syncs stale config, and draws immediately.
        minimized = false
        innerSize = (1280, 720)
        XCTAssertTrue(clearSurfaceCoverOnResize(life: &life, backoff: &backoff, size: innerSize, minimized: false))
        XCTAssertTrue(life.isUncovered)
        XCTAssertFalse(backoff.waiting(now: now))
        XCTAssertTrue(runStep())
        XCTAssertEqual(configSize.0, 1280)
        XCTAssertEqual(configSize.1, 720)
        XCTAssertEqual(configureCalls, 1)
        XCTAssertEqual(acquireCalls, 2)
        XCTAssertTrue(surfaceOk)

        // 4. Clearing .surface on resize preserves an explicit .system cover.
        _ = life.cover(.system, on: true)
        _ = life.cover(.surface, on: true)
        XCTAssertTrue(clearSurfaceCoverOnResize(life: &life, backoff: &backoff, size: (1280, 720), minimized: false))
        XCTAssertFalse(life.isCoveredBy(.surface))
        XCTAssertTrue(life.isCovered)
        _ = life.cover(.system, on: false)

        // 5. Failed stale-size reconfigure invalidates surfaceOk and never acquires.
        reconfigureSucceeds = false
        innerSize = (1440, 900)
        XCTAssertFalse(runStep())
        XCTAssertFalse(surfaceOk)
        XCTAssertEqual(configureCalls, 2)
        XCTAssertEqual(acquireCalls, 2)
    }

    func testAndroidAndWebZeroSizeAcquireGuards() {
        // Android resize guard rejects zero dims without calling configure.
        var cfg = AndroidSurfaceConfiguration(width: 800, height: 600)
        var health = AndroidEmbedSurfaceHealth.ready
        var configureCalled = false
        let resizeRes = AndroidSurfaceGuard.applyResizeConfig(&cfg, surfaceHealth: &health, size: (0, 600)) { _ in
            configureCalled = true
            return .success(())
        }
        XCTAssertFalse(configureCalled)
        if case .success = resizeRes { XCTFail("zero-width Android resize must fail") }
        XCTAssertEqual(cfg.width, 800)

        // AndroidSharedSurface.acquire skips zero-sized config as .occluded.
        let shared = AndroidSharedSurface()
        shared.setConfigForTesting(AndroidSurfaceConfiguration(width: 0, height: 600))
        var textureCalled = false
        let acq: AndroidSurfaceAcquire<Int> = shared.acquire(
            gpuLost: { false },
            getTexture: { textureCalled = true; return .ready(1) },
            reconfigure: { _ in .success(()) }
        )
        XCTAssertEqual(acq, .missed(.occluded))
        XCTAssertFalse(textureCalled)

        // WebSurfaceHealth.canAcquire guards zero dimensions.
        let webReady = WebSurfaceHealth.ready(failures: 0)
        XCTAssertFalse(webReady.canAcquire(width: 0, height: 600))
        XCTAssertFalse(webReady.canAcquire(width: 800, height: 0))
        XCTAssertTrue(webReady.canAcquire(width: 800, height: 600))
        XCTAssertFalse(WebSurfaceHealth.gaveUp.canAcquire(width: 800, height: 600))
    }
}
