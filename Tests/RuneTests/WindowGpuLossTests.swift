import Foundation
import Testing
@testable import Rune

@Suite("Window GPU loss lifetime and isolation")
struct WindowGpuLossTests {
    @MainActor @Test func terminalLossEndsCompositionCaptureLocksAndPendingDialogs() {
        struct Model { var answers: [FileDialogResult] = [] }
        let rt = Runtime(state: Model(), viewport: Vec2(64, 64)) { _, _ in
            el().key("box").size(64, 64).onClick { _, _ in }
        }
        _ = rt.frame(at: 0)
        rt.update(at: 0.01) { _, tx in
            tx.openFile { (state: inout Model, result: FileDialogResult, _) in state.answers.append(result) }
        }
        rt.pointerMove(to: Vec2(10, 10), at: 0.02)
        rt.pointerDown(at: Vec2(10, 10), at: 0.03)
        rt.setKeyModifierState(KeyModifierState().withCapsLock(true).withHyper(true))
        _ = rt.consumeImeReset()
        #expect(rt.pointerCaptured)
        #expect(rt.fileDialog != nil)
        rt.windDownTerminalGpu("window device lost")
        #expect(rt.keyModifierState() == KeyModifierState())
        #expect(!rt.pointerCaptured)
        #expect(rt.imeReset)
        #expect(rt.inputMachines.pendingKeysLost)
        #expect(!rt.liveVisible)
        #expect(rt.fileDialog == nil)
        #expect(rt.state.answers == [.failure(FileDialogError("window device lost"))])
    }

    private final class Observations: @unchecked Sendable {
        private let lock = NSLock()
        private var events = [String]()
        func append(_ value: String) { lock.withLock { events.append(value) } }
        var values: [String] { lock.withLock { events } }
    }

    @Test func policyPreservesHealthyDevicesAndDoesNotRetryTerminalLoss() {
        for failed in [false, true] {
            for lost in [false, true] {
                for missing in [false, true] {
                    let terminal = decideLostSurface(.terminal, latchFailed: failed, gpuLost: lost,
                                                     surfaceMissing: missing)
                    let recover = decideLostSurface(.recover, latchFailed: failed, gpuLost: lost,
                                                    surfaceMissing: missing)
                    #expect(terminal == (failed || lost ? .latchTerminal : (missing ? .recreateSurfaceSameDevice : .healthy)))
                    #expect(recover == (lost || missing ? .recover : .healthy))
                }
            }
        }
        for count in 0...4 {
            #expect(decideHandoverFailure(.terminal, tries: count, maxTries: 3) == .latchTerminal)
            #expect(decideHandoverFailure(.recover, tries: count, maxTries: 3) == .retryOrStayOnCpu(retry: count < 3))
        }
    }

    @Test func applicationAndSpecsPropagatePolicyAndPublishToOldHandlesWithoutCycles() {
        weak var weakShared: AppShared<Int>?
        let held: GpuLossLatch?
        do {
            let app = App(state: 1) { _, _ in el().sizeFull() }
            let copy = app.sharedHandle
            weakShared = copy.shared
            #expect(app.gpuLossPolicyValue == .recover)
            #expect(copy.shared.gpuLossLatch == nil)
            let terminal = app.gpuLossPolicy(.terminal)
            let spec = AppWindowSpec(key: "window", app: terminal.intoSpec())
            #expect(spec.gpuLossPolicy == .terminal)
            #expect(spec.gpuLossPolicy(.recover).appSpec.gpuLossPolicy == .recover)
            #expect(terminal.makeRuntime().gpuLossPolicy == .terminal)
            held = copy.shared.gpuLossLatch
            #expect(held != nil)
            held?.recordFailure(kind: .initFailed, message: "missing adapter")
            #expect(copy.windowError == "missing adapter")
        }
        #expect(weakShared == nil)
        #expect(held?.isFailed == true)
    }

    @Test func publishesReasonBeforeOneShotWakeOnlyAfterTextureReleaseCanTeardown() {
        let device = GpuDeviceTracker()
        let shared = AppShared<Int>()
        let handle = WindowHandle(key: "terminal")
        let notices = Observations()
        let host = WindowGpuLoss(policy: .terminal)
        host.attach(to: device, shared: shared, handle: handle, waker: Waker {
            notices.append("\(handle.failure() ?? "")/\(shared.windowError ?? "")")
        })
        host.textureAcquired()
        device.recordUncapturedError(kind: "validation", message: "bad bind")
        #expect(notices.values == ["bad bind/bad bind"])
        #expect(host.pollLoss())
        #expect(!host.enterTeardown())
        #expect(host.terminal.hasLiveTexture)
        #expect(!host.terminal.hasEntered)
        #expect(host.textureReleased())
        #expect(host.terminal.hasEntered)
        #expect(!host.enterTeardown())
        device.markLost(reason: "later device reset")
        #expect(notices.values.count == 1)
        #expect(host.reason == "bad bind")
        #expect(!host.terminal.hasLiveTexture)
    }

    @Test func cleanDropOfOneTerminalWindowLeavesSiblingsAndRecoveryIndependent() {
        let device = GpuDeviceTracker()
        let removed = WindowGpuLoss(policy: .terminal)
        let sibling = WindowGpuLoss(policy: .terminal)
        let recover = WindowGpuLoss(policy: .recover)
        let notices = Observations()
        let stopped = AppShared<Int>(), visible = AppShared<Int>(), healthy = AppShared<Int>()
        removed.attach(to: device, shared: stopped, handle: WindowHandle(key: "a"),
                       waker: Waker { notices.append("removed") })
        sibling.attach(to: device, shared: visible, handle: WindowHandle(key: "b"),
                       waker: Waker { notices.append("sibling") })
        recover.attach(to: device, shared: healthy, handle: WindowHandle(key: "c"),
                       waker: Waker { notices.append("recover") })
        removed.disconnect()
        #expect(recover.recoverArmed)
        device.recordUncapturedError(kind: "validation", message: "pipeline failed")
        #expect(!removed.failed && sibling.failed && !recover.failed)
        #expect(visible.windowError == "pipeline failed")
        #expect(stopped.windowError == nil && healthy.windowError == nil)
        #expect(!device.isLost && recover.recoverArmed)
        #expect(notices.values == ["sibling"])
        device.markLost(reason: "device unplugged")
        device.markLost(reason: "duplicate")
        #expect(notices.values == ["sibling", "recover"])
        #expect(!recover.recoverArmed)
        #expect(!removed.failed && !recover.failed)
        #expect(sibling.reason == "pipeline failed")
        #expect(device.lossReason == "device unplugged")
        #expect(sibling.enterTeardown())
        #expect(!sibling.enterTeardown())
    }

    @Test func lateRegistrationsFireOnceAndMayQueryDeviceInsideWake() {
        let device = GpuDeviceTracker()
        let notices = Observations()
        let disconnected = device.registerRecoverWake(Waker { notices.append("wrong") })
        disconnected.cancel()
        device.markLost(reason: "removed")
        let hook = device.registerRecoverWake(Waker { notices.append(device.lossReason ?? "") })
        #expect(notices.values == ["removed"])
        #expect(!hook.active && !disconnected.active)
        let latch = GpuLossLatch()
        let terminal = device.attachTerminalLatch(latch)
        #expect(!terminal.active)
        #expect(latch.reason == "removed")
    }

    @Test func attachedTerminalStateSurvivesTheOneShotCallbackOnlyUntilDisconnect() {
        let device = GpuDeviceTracker()
        let latch = GpuLossLatch()
        let owner = device.attachTerminalLatch(latch)
        #expect(!device.isLostOrTerminalFailed)
        device.driverError(kind: "validation", message: "bad shader")
        #expect(!owner.active && !device.isLost)
        #expect(device.isLostOrTerminalFailed)
        let second = GpuLossLatch()
        let sibling = device.attachTerminalLatch(second)
        #expect(device.isLostOrTerminalFailed)
        owner.cancel()
        #expect(!device.isLostOrTerminalFailed)
        _ = second.recordFailure(kind: .uncapturedError, message: "composition stopped")
        #expect(device.isLostOrTerminalFailed)
        sibling.cancel()
        #expect(!device.isLostOrTerminalFailed)
        device.markLost(reason: "removed")
        #expect(device.isLostOrTerminalFailed)
    }

    @Test func restoringCallbacksKeepsTheLossWakeAndExistingErrorBudget() {
        let device = GpuDeviceTracker()
        let notices = Observations()
        let wake = device.registerRecoverWake(Waker { notices.append("wake") })
        #expect(!device.hasSurfaceErrorPolicy)
        device.installSurfaceErrorPolicy()
        device.driverError(kind: "validation", message: "invalid draw")
        #expect(device.errorGeneration == 1 && device.printedErrorCount == 1)
        device.setDeviceLostCallback { _, _ in notices.append("foreign loss") }
        device.setUncapturedErrorCallback { value in notices.append(value) }
        device.driverError(kind: "validation", message: "foreign error")
        #expect(device.errorGeneration == 1)
        device.restoreDeviceCallbacks()
        #expect(device.hasSurfaceErrorPolicy)
        device.driverError(kind: "validation", message: "invalid draw")
        #expect(device.errorGeneration == 2 && device.printedErrorCount == 1)
        device.driverLost(.destroyed, message: "removed")
        device.driverLost(.unknown, message: "duplicate")
        #expect(notices.values == ["foreign error", "wake"])
        #expect(device.lossReason == "removed" && !wake.active)
    }

    @Test func restorationOnALostDeviceDeliversOnceAndACleanDropStaysSilent() {
        for clean in [true, false] {
            let device = GpuDeviceTracker()
            let notices = Observations()
            let registration = device.registerRecoverWake(Waker { notices.append("wake") })
            device.setDeviceLostCallback { _, _ in notices.append("engine") }
            if clean { device.markCleanDrop() }
            device.driverLost(.destroyed, message: "destroy")
            device.restoreDeviceCallbacks()
            device.restoreDeviceCallbacks()
            #expect(notices.values == (clean ? ["engine"] : ["engine", "wake"]))
            #expect(device.isLost && !device.hasSurfaceErrorPolicy)
            #expect(registration.active == clean)
        }
    }

    @Test func aRecoverWakeCanDropItsRegistrationAndInstallASecondOne() {
        final class Holder: @unchecked Sendable { var registration: GpuLossRegistration? }
        let holder = Holder(), tracker = GpuDeviceTracker(), events = Observations()
        holder.registration = tracker.registerRecoverWake(Waker {
            holder.registration?.cancel()
            events.append("outer")
            holder.registration = tracker.registerRecoverWake(Waker { events.append("inner") })
        })
        tracker.driverLost(.unknown, message: "driver")
        #expect(events.values == ["outer", "inner"])
        #expect(holder.registration?.active == false)
    }

    @Test func onlyDueVisibleWaylandGpuWindowsReceiveARecoveryPaint() {
        let shown = WindowLife.shown(sight: .seen)
        for life in [WindowLife.unopened, .hidden(at: 0), .finished, shown] {
            for bits in 0..<64 {
                let needs = recoveryPaintEligible(
                    wayland: bits & 1 != 0, life: life, recover: bits & 2 != 0, cpuDraws: bits & 4 != 0,
                    exiting: { bits & 8 != 0 }, due: { bits & 16 != 0 }, minimized: { bits & 32 != 0 })
                #expect(needs == (life == shown && bits == 19))
            }
        }
    }

    @Test func latchedWindowsStillAcceptCloseAndShellTraffic() {
        #expect(LatchedWakeAction.classify(.close) == .closeOrHide)
        #expect(LatchedWakeAction.classify(.hide) == .closeOrHide)
        #expect(LatchedWakeAction.classify(.show) == .drop)
        #expect(LatchedWakeAction.classify(.open) == .drop)
        #expect(LatchedWakeAction.classify(.setTransparent(true)) == .drop)
        #expect(LatchedWakeAction.classify(.setTitle("safe")) == .nonGpuShell)
        #expect(LatchedWakeAction.classify(.setPosition(x: 4, y: 5)) == .nonGpuShell)
    }
}
