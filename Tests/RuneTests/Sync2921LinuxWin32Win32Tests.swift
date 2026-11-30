import XCTest
@testable import Rune

final class Sync2921LinuxWin32Win32Tests: XCTestCase {

    // MARK: - Aspect Ratio, Backdrop, Clicks, Cloak, Dark Mode, Window Options

    func testWin32AspectRatioAndSystemBackdrop() {
        XCTAssertEqual(Win32AspectRatio.SizingEdge.fromWmsz(8), .bottomRight)
        XCTAssertNil(Win32AspectRatio.SizingEdge.fromWmsz(0))

        // Dragging right edge of 16:9 window with 16x39 chrome preserves top-left anchor.
        let adjusted = Win32AspectRatio.adjustSizingRect(
            rect: [100, 200, 100 + 320 + 16, 200 + 500 + 39],
            edge: .right,
            chrome: (16, 39),
            ratio: (16.0, 9.0)
        )
        XCTAssertEqual(adjusted[0], 100)
        XCTAssertEqual(adjusted[1], 200)
        XCTAssertEqual(adjusted[2] - adjusted[0] - 16, 320)
        XCTAssertEqual(adjusted[3] - adjusted[1] - 39, 180)

        // Top-left corner preserves bottom-right anchor.
        let tl = Win32AspectRatio.adjustSizingRect(
            rect: [0, 0, 500, 500],
            edge: .topLeft,
            chrome: (0, 0),
            ratio: (2.0, 1.0),
            minContent: (100, 50),
            maxContent: (400, 200)
        )
        XCTAssertEqual(tl[2], 500)
        XCTAssertEqual(tl[3], 500)
        XCTAssertEqual(tl[2] - tl[0], 400)
        XCTAssertEqual(tl[3] - tl[1], 200)

        // Win32 SystemBackdrop tracker: zero DWM calls on default .none, dedup, dark sync, fallback.
        struct FakeSeam: Win32BackdropSeam {
            var calls: [(String, Int32)] = []
            var hr: Int32 = 0
            mutating func setSystemBackdrop(hwnd: Int, value: Int32) -> Int32 { calls.append(("backdrop", value)); return hr }
            mutating func setImmersiveDarkMode(hwnd: Int, dark: Bool) -> Int32 { calls.append(("dark", dark ? 1 : 0)); return 0 }
        }

        var tracker = Win32SystemBackdrop.BackdropTracker()
        var seam = FakeSeam()
        let noneInputs = Win32SystemBackdrop.Inputs(requested: .none, build: 22621)
        let s0 = tracker.sync(hwnd: 1, inputs: noneInputs, isOverlay: false, forceReapply: false, dark: true, seam: &seam)
        XCTAssertEqual(s0.active, .none)
        XCTAssertTrue(seam.calls.isEmpty)

        let acrylic = Win32SystemBackdrop.Inputs(requested: .acrylic, build: 22621)
        XCTAssertEqual(Win32SystemBackdrop.windowsSupportedMask(acrylic), 0b111)
        let s1 = tracker.sync(hwnd: 1, inputs: acrylic, isOverlay: false, forceReapply: false, dark: true, seam: &seam)
        XCTAssertEqual(s1.active, .acrylic)
        XCTAssertFalse(s1.opaqueFallback)
        XCTAssertEqual(seam.calls.count, 2)

        // Steady frame emits zero extra DWM calls.
        _ = tracker.sync(hwnd: 1, inputs: acrylic, isOverlay: false, forceReapply: false, dark: true, seam: &seam)
        XCTAssertEqual(seam.calls.count, 2)

        // Pre-22621 build clears active backdrop and requests opaque fallback for non-overlay.
        let win10 = Win32SystemBackdrop.Inputs(requested: .mica, build: 19045)
        let s2 = tracker.sync(hwnd: 1, inputs: win10, isOverlay: false, forceReapply: false, dark: true, seam: &seam)
        XCTAssertEqual(s2.active, .none)
        XCTAssertTrue(s2.opaqueFallback)
        XCTAssertEqual(seam.calls.last?.1, Win32SystemBackdrop.dwmsbtNone)
    }

    func testWin32ClicksCloakDarkModeAndOptions() {
        var clicks = [Win32Clicks.Click(down: true, x: 10, y: 20), Win32Clicks.Click(down: false, x: 12, y: 22)]
        XCTAssertNil(Win32Clicks.takeClick(&clicks, down: false))
        let p = Win32Clicks.takeClick(&clicks, down: true)
        XCTAssertEqual(p?.0, 10)
        XCTAssertEqual(clicks.count, 1)

        // Cloak with transition suppression calls dwmFlush before re-enabling transitions.
        struct FakeCloakSeam: Win32CloakSeam {
            var log: [String] = []
            var allowCloak = true
            mutating func setCloaked(_ cloaked: Bool) -> Bool { log.append("cloak:\(cloaked)"); return allowCloak }
            mutating func setTransitionsDisabled(_ disabled: Bool) { log.append("trans:\(disabled)") }
            mutating func dwmFlush() { log.append("flush") }
            mutating func activate() { log.append("activate") }
        }
        var cloak = Win32Cloak.CloakTracker()
        var cSeam = FakeCloakSeam()
        cloak.applyWith(.hold(until: 5.0, activate: true, suppressTransitions: true), seam: &cSeam)
        cloak.applyWith(.lift, seam: &cSeam)
        XCTAssertEqual(cSeam.log, ["trans:true", "cloak:true", "cloak:false", "flush", "trans:false", "activate"])
        XCTAssertTrue(Win32Cloak.sizeMatches(surface: (800, 600), windowInner: (800, 600), maxDim: 4096))
        XCTAssertFalse(Win32Cloak.sizeMatches(surface: (400, 300), windowInner: (800, 600), maxDim: 4096))

        // Dark mode 3-layer controller.
        XCTAssertEqual(Win32DarkMode.menuThemeForWindow(effectiveScheme: .system, backdropDark: true, systemDark: false), .dark)
        XCTAssertEqual(Win32DarkMode.menuThemeForWindow(effectiveScheme: .system, backdropDark: false, systemDark: false), .system)
        var mc = Win32DarkMode.ModeController()
        XCTAssertEqual(mc.setBase(.dark).setMode, Win32DarkMode.forceDark)
        let qEnter = mc.enterQuery(flushIfSystem: false)
        XCTAssertEqual(qEnter.setMode, Win32DarkMode.allowDark)
        XCTAssertTrue(qEnter.refresh)
        let qExit = mc.exitQuery()
        XCTAssertEqual(qExit.setMode, Win32DarkMode.forceDark)
        XCTAssertTrue(Win32DarkMode.shouldRefreshColorPolicyArea(Array("immersivecolorset".utf16)))
        XCTAssertFalse(Win32DarkMode.shouldRefreshColorPolicyArea(Array("Environment".utf16)))

        // Window options extended style + unframed fullscreen action + Win32WindowLook deadline(covered:).
        let ex = Win32WindowOptionsSupport.applyExStyle(
            current: Win32WindowOptionsSupport.wsExAppWindow,
            noActivate: true,
            toolWindow: true
        )
        XCTAssertNotEqual(ex & Win32WindowOptionsSupport.wsExNoActivate, 0)
        XCTAssertNotEqual(ex & Win32WindowOptionsSupport.wsExToolWindow, 0)
        XCTAssertEqual(ex & Win32WindowOptionsSupport.wsExAppWindow, 0)
        XCTAssertEqual(Win32CustomFrame.unframedAction(message: Win32CustomFrame.wmEraseBkgnd), .eraseHandled)
        XCTAssertEqual(Win32CustomFrame.unframedAction(message: Win32CustomFrame.wmNcActivate), .suppressNcActivate)

        var look = Win32WindowLook.due
        look.found(seen: false, moving: true, at: 10.0)
        XCTAssertEqual(look.deadline(covered: true), 10.25)
        XCTAssertNil(look.deadline(covered: false))
    }

    // MARK: - Touch Input, Layered Overlay, Placement & Pointer Hook

    func testWin32TouchLayeredPlacementAndPointerHook() {
        let slate = Win32TouchInput.SystemTouchMetrics(
            maxTouches: 10,
            digitizer: Win32TouchInput.nidReady | Win32TouchInput.nidIntegratedTouch,
            slateMode: 0,
            mousePresent: 1
        )
        XCTAssertTrue(Win32TouchInput.isTabletPosture(slate))
        XCTAssertEqual(Win32TouchInput.classifyExtraInfo(0xFF51_5781), .touch)
        XCTAssertEqual(Win32TouchInput.classifyExtraInfo(0xFF51_5701), .pen)
        XCTAssertEqual(Win32TouchInput.classifyExtraInfo(0), .mouse)
        XCTAssertEqual(
            Win32TouchInput.classifyWin32Message(message: Win32TouchInput.wmPointerDown, wparam: 7) { _ in Win32TouchInput.ptPen },
            .pen
        )
        XCTAssertTrue(Win32TouchInput.isTabletSettingChangeArea("ConvertibleSlateMode"))

        // Layered overlay header, exStyle never has WS_EX_NOREDIRECTIONBITMAP, 128MiB cap.
        let hdr = Win32LayeredOverlay.DibHeaderSpec.topDownBgra(width: 200, height: 100)
        XCTAssertEqual(hdr.width, 200)
        XCTAssertEqual(hdr.height, -100)
        let style = Win32LayeredOverlay.overlayLayeredExStyle(
            current: Win32WindowOptionsSupport.wsExNoRedirectionBitmap,
            mode: .all,
            takesKeys: false
        )
        XCTAssertEqual(style & Win32WindowOptionsSupport.wsExNoRedirectionBitmap, 0)
        XCTAssertNotEqual(style & Win32WindowOptionsSupport.wsExLayered, 0)
        let capped = Win32LayeredOverlay.boundedLayeredSize(logical: (8000, 8000), scale: 1.0)
        XCTAssertLessThanOrEqual(Int(capped.0) * Int(capped.1) * 4, Win32LayeredOverlay.maxLayeredBytes)

        // Bottom-anchored placement grows upward keeping bottom fixed.
        let plan = Win32Placement.planWindowPos(
            current: [100, 400, 300, 200],
            outer: (300, 350),
            minOuter: (100, 100),
            center: false,
            visible: [0, 0, 1920, 1080],
            anchor: .bottomLeft
        )
        XCTAssertEqual(plan.y + plan.cy, 600)
        XCTAssertTrue(plan.moved)
        XCTAssertTrue(plan.resized)

        // Malformed placement inputs and non-positive/non-finite scales must never trap.
        let malformed = Win32Placement.planWindowPos(
            current: [10, 20],
            outer: (300, 350),
            minOuter: (100, 100),
            center: false,
            visible: [],
            anchor: .topLeft
        )
        XCTAssertFalse(malformed.moved)
        XCTAssertFalse(malformed.resized)
        XCTAssertEqual(malformed.x, 10)
        XCTAssertEqual(malformed.y, 20)
        XCTAssertEqual(Win32Placement.rescaled(size: (800, 600), from: 0.0, to: 1.5).0, 800)
        XCTAssertEqual(Win32Placement.rescaled(size: (800, 600), from: .nan, to: 1.5).1, 600)
        XCTAssertEqual(Win32Placement.rescaled(size: (800, 600), from: 1.0, to: -2.0).0, 800)
        XCTAssertEqual(Win32Placement.rescaled(size: (800, 600), from: 1.0, to: .infinity).1, 600)
        XCTAssertEqual(Win32Placement.rescaled(size: (800, 600), from: 1.0, to: 1.5).0, 1200)
        XCTAssertEqual(Win32Placement.rescaled(size: (800, 600), from: 1.0, to: 1.5).1, 900)

        // Pointer hook overrides stale GetCursorPos within 250ms and expires at 250ms.
        var hook = Win32PointerHook.HookTracker()
        hook.record(point: (500, 300), cursorBefore: (100, 100), at: 1.0)
        let g = hook.generation
        XCTAssertEqual(hook.finishResolve(snapGen: g, cursor: (100, 100), now: 1.1)?.0, 500)
        XCTAssertEqual(hook.finishResolve(snapGen: g, cursor: (100, 100), now: 1.25)?.0, 100)
    }

    // MARK: - OLE Drop Session, Modal Tick, Resize Sync, Present Time, Slot, Video, Credentials, Power, Tray, UIA

    func testWin32DropSessionModalTickAndResizeSync() {
        var sm = Win32DropSession.SessionMachine<String>()
        let (a1, _) = sm.beginEnter()
        XCTAssertTrue(sm.commitEnter(.init(
            attempt: a1, data: "obj1", files: true, pt: (10, 20),
            allowed: Win32DropSession.effectCopy | Win32DropSession.effectMove,
            chosen: Win32DropSession.effectCopy
        )))
        XCTAssertEqual(sm.finishHelperEnter(attempt: a1, ok: true), .activated)

        let fbPlan = sm.setFeedback(DropFeedback.moveFiles().description(.moveTo("Inbox")))
        XCTAssertEqual(fbPlan?.newEffect, Win32DropSession.effectMove)
        XCTAssertEqual(fbPlan?.descChanged, true)
        XCTAssertEqual(sm.finishDescription(attempt: a1, desired: fbPlan?.desired, ok: true), .applied)

        // Stale continuation after endSession returns staleUndo when writing description.
        _ = sm.endSession()
        XCTAssertEqual(sm.finishDescription(attempt: a1, desired: .moveTo("Inbox"), ok: true), .staleUndo)

        // #2962: COM guard contains failures inside guardEffect, writes DROPEFFECT_NONE, and leaves session uncorrupted.
        struct DropGuardReentrancyError: Error {}
        var guardedEffect: UInt32 = Win32DropSession.effectCopy | Win32DropSession.effectMove
        XCTAssertFalse(Win32DropTargetComGuard.guardEffect(&guardedEffect) { throw DropGuardReentrancyError() })
        XCTAssertEqual(guardedEffect, Win32DropSession.effectNone)

        // ModalTick demand & loop transitions.
        let demand = Win32ModalTick.computeModalDemand(.init(drawable: true, nextDeadline: 2.5))
        XCTAssertEqual(demand, .at(2.5))
        var mState = Win32ModalTick.State.initial
        _ = Win32ModalTick.step(state: &mState, event: .setDemand(demand: .continuous, now: 1.0))
        XCTAssertEqual(Win32ModalTick.step(state: &mState, event: .enterSizeMove(now: 1.0)).array, [.armTimer(intervalMs: 8)])
        XCTAssertEqual(Win32ModalTick.step(state: &mState, event: .timerTick(now: 1.008)).array, [.invalidate])
        XCTAssertEqual(Win32ModalTick.step(state: &mState, event: .exitSizeMove).array, [.disarmTimer])

        // ResizeSync state machine: pure move stays idle; resize primes for 2 DWM frames then detaches.
        var rsSeq = Seq()
        var rs = Win32ResizeSync.State.idle
        let elig = Win32ResizeSync.Eligibility(optIn: true)
        _ = Win32ResizeSync.step(seq: &rsSeq, state: &rs, event: .enterSizeMove(eligibility: elig))
        XCTAssertEqual(Win32ResizeSync.step(seq: &rsSeq, state: &rs, event: .resize(width: 600, height: 400, eligibility: elig)).array, [.beginDrag(width: 600, height: 400)])
        _ = Win32ResizeSync.step(seq: &rsSeq, state: &rs, event: .dragStarted(width: 600, height: 400, dwmFrame: 100))
        XCTAssertTrue(rs.isPriming)
        XCTAssertTrue(Win32ResizeSync.step(seq: &rsSeq, state: &rs, event: .dragFramePresented(dwmFrame: 101)).isEmpty)
        XCTAssertEqual(Win32ResizeSync.step(seq: &rsSeq, state: &rs, event: .dragFramePresented(dwmFrame: 102)).array, [.detachDcomp])
        XCTAssertFalse(rs.isPriming)
        let exitEff = Win32ResizeSync.step(seq: &rsSeq, state: &rs, event: .exitSizeMove(now: 10.0)).array
        XCTAssertEqual(exitEff, [.requestExitFrame, .wakeAt(10.5)])
        XCTAssertEqual(Win32ResizeSync.step(seq: &rsSeq, state: &rs, event: .exitFrameCompleted).array, [.attachDcomp, .releaseDragResources])

        let (dst, src) = Win32ResizeSync.validRects(newClient: [10, 10, 110, 110], oldClient: [50, 50, 150, 150])
        XCTAssertEqual(dst, [50, 50, 110, 110])
        XCTAssertEqual(src, [50, 50, 110, 110])
    }

    func testWin32PresentTimeSlotVideoCredentialsPowerTrayAndUia() throws {
        // DXGI presentation timestamps + u32 wraparound.
        struct FakeDxgi: Win32DxgiStatsSeam {
            var count: UInt32
            var stats: Win32PresentTime.StatsRead
            var qpc: (Int64, Int64)?
            func lastPresentCount() -> UInt32? { count }
            func frameStatistics() -> Win32PresentTime.StatsRead { stats }
            func qpcClock() -> (qpcNow: Int64, qpcFreq: Int64)? { qpc }
        }
        var pt = Win32PresentTime.DxgiPresentTracker()
        let c1 = pt.recordPresentWith(seam: FakeDxgi(count: UInt32.max, stats: .pending, qpc: nil), now: 10.0, refreshHz: 120.0)
        let c2 = pt.recordPresentWith(seam: FakeDxgi(count: 1, stats: .pending, qpc: nil), now: 10.008, refreshHz: 120.0)
        XCTAssertEqual(c1, UInt64(UInt32.max))
        XCTAssertEqual(c2, UInt64(UInt32.max) + 2)
        var out: [(UInt64, Double?)] = []
        let act = pt.pollWith(
            seam: FakeDxgi(count: 1, stats: .sample(.init(presentCount: 1, syncQpcTime: 9_990_000)), qpc: (10_000_000, 10_000_000)),
            now: 10.012, refreshHz: 120.0, pending: [c1!, c2!], out: &out
        )
        XCTAssertEqual(act, .completed)
        XCTAssertEqual(out.count, 2)
        XCTAssertNil(out[0].1) // older dropped frame never gets fabricated timestamp
        XCTAssertEqual(out[1].1!, 10.011, accuracy: 1e-5)

        // SwapChainSlot keeps state on ok reconfigure, resets on failed reconfigure.
        struct FakeWaitable: Win32WaitableSeam {
            var signalled = false
            mutating func pollSignalled() -> Bool { let r = signalled; signalled = false; return r }
            mutating func registerWait() -> Bool { true }
        }
        var slot = Win32SwapChainSlot.SlotMachine()
        var wSeam = FakeWaitable()
        slot.presented()
        XCTAssertEqual(slot.take(hasWaitable: true, seam: &wSeam), .later)
        slot.reconfigured(ok: true)
        XCTAssertTrue(slot.isWaiting)
        slot.reconfigured(ok: false)
        XCTAssertFalse(slot.isWaiting)

        // Video layer visual keyed by monotonic id even when HANDLE recycled.
        var kept: (visual: String, id: UInt64)? = nil
        var removed: [String] = []
        _ = Win32VideoLayerVisual.visualFor(kept: &kept, surface: .init(handle: 0xAA, id: 1), make: { _ in "v1" }, remove: { removed.append($0) })
        _ = Win32VideoLayerVisual.visualFor(kept: &kept, surface: .init(handle: 0xAA, id: 2), make: { _ in "v2" }, remove: { removed.append($0) })
        XCTAssertEqual(removed, ["v1"])
        XCTAssertTrue(Win32VideoLayerVisual.retireDrawnVisual(phase: .drawn, kept: &kept, remove: { removed.append($0) }))
        XCTAssertEqual(removed, ["v1", "v2"])

        // Credentials validation & zeroization.
        try Win32Credentials.validateWrite(service: "dev.rune.App", account: "alice", secretCount: 32)
        XCTAssertThrowsError(try Win32Credentials.validateWrite(service: "s", account: "a", secretCount: 3000)) { err in
            XCTAssertEqual(err as? CredentialError, .invalid)
        }
        XCTAssertEqual(Win32Credentials.errorFromCode(call: "CredReadW", code: Win32Credentials.errorAccessDenied), .denied)
        var secret: [UInt8] = [1, 2, 3, 4]
        Win32Credentials.zeroize(&secret)
        XCTAssertEqual(secret, [0, 0, 0, 0])

        // Power interactive vs dark wake deduplication.
        var pw = Win32PowerEvents.WinWakeState.awake
        XCTAssertEqual(Win32PowerEvents.stepWinPower(state: &pw, wparam: Win32PowerEvents.pbtApmSuspend) { false }, .willSleep)
        XCTAssertEqual(Win32PowerEvents.stepWinPower(state: &pw, wparam: Win32PowerEvents.pbtApmResumeAutomatic) { false }, .didWake(user: true))
        XCTAssertNil(Win32PowerEvents.stepWinPower(state: &pw, wparam: Win32PowerEvents.pbtApmResumeSuspend) { false })
        XCTAssertEqual(Win32PowerEvents.mapWinSessionChange(wparam: Win32PowerEvents.wtsSessionLock), .screenLocked)

        // Drag format cache & tray helpers.
        var fmt = Win32DragFormatCache()
        var regCount = 0
        XCTAssertEqual(fmt.getOrRegister(mime: "text/URI-List") { _ in regCount += 1; return 0xC001 }, 0xC001)
        XCTAssertEqual(fmt.getOrRegister(mime: "text/uri-list") { _ in regCount += 1; return 0xC002 }, 0xC001)
        XCTAssertEqual(regCount, 1)
        XCTAssertEqual(Win32TrayHelpers.rectToXYWH(left: 10, top: 20, right: 42, bottom: 52), [10, 20, 32, 32])
        XCTAssertEqual(
            Win32TrayHelpers.menuItemFlags(enabled: false, checked: true),
            Win32TrayHelpers.mfString | Win32TrayHelpers.mfGrayed | Win32TrayHelpers.mfChecked
        )
        XCTAssertEqual(Win32TrayHelpers.andMaskRowStride(width: 16), 2)
        XCTAssertEqual(Win32TrayHelpers.andMaskRowStride(width: 17), 4)

        // UIA focus machine & nested re-entrant reconciliation.
        var uia = Win32UiaFocus.HostFocus.unfocused
        let nf = Win32UiaFocus.NativeFocus.fromHandles(hwnd: 100, foreground: 100, focus: 100)
        let unfocused = Win32UiaFocus.NativeFocus.fromHandles(hwnd: 100, foreground: 200, focus: 0)
        let ev = Win32UiaFocus.focusEventForMessage(message: Win32UiaFocus.wmActivateApp, wparam: 1) { nf }!
        XCTAssertEqual(Win32UiaFocus.step(state: &uia, event: ev).array, [.updateAdapter(true)])
        XCTAssertEqual(Win32UiaFocus.step(state: &uia, event: .killFocus).array, [.updateAdapter(false)])

        // Re-entrancy during `onUpdate`: nested `apply` observes `busy == true`, sets
        // `reconcilePending = true` without re-entering, and drains after outer borrow ends.
        let controller = Win32UiaFocus.ReentrantController(initial: unfocused)
        var liveFocus = nf
        var observedUpdates: [Bool] = []
        var sawBusyDuringNested = false
        var sawPendingDuringNested = false
        var injectedNested = false
        controller.apply(
            event: .setFocus(nf),
            sample: { liveFocus },
            onUpdate: { focused in
                observedUpdates.append(focused)
                if focused && !injectedNested {
                    injectedNested = true
                    liveFocus = unfocused
                    sawBusyDuringNested = controller.busy
                    controller.apply(
                        event: .killFocus,
                        sample: { liveFocus },
                        onUpdate: { observedUpdates.append($0) }
                    )
                    sawPendingDuringNested = controller.reconcilePending
                }
            }
        )
        XCTAssertTrue(sawBusyDuringNested)
        XCTAssertTrue(sawPendingDuringNested)
        XCTAssertEqual(observedUpdates, [true, false])
        XCTAssertEqual(controller.focus, .unfocused)
        XCTAssertFalse(controller.busy)
        XCTAssertFalse(controller.reconcilePending)

        // Re-entrancy during `withBusyAdapter` (tree update borrow): nested focus gain is
        // deferred until `body` returns and then reconciled against live native state.
        var treeUpdates: [Bool] = []
        liveFocus = nf
        let entered = controller.withBusyAdapter(
            sample: { liveFocus },
            onUpdate: { treeUpdates.append($0) },
            body: {
                XCTAssertTrue(controller.busy)
                controller.apply(
                    event: .activateApp(nf),
                    sample: { liveFocus },
                    onUpdate: { treeUpdates.append($0) }
                )
                XCTAssertTrue(controller.reconcilePending)
                XCTAssertTrue(treeUpdates.isEmpty)
            }
        )
        XCTAssertTrue(entered)
        XCTAssertEqual(treeUpdates, [true])
        XCTAssertEqual(controller.focus, .focused)
        XCTAssertFalse(controller.busy)
        XCTAssertFalse(controller.reconcilePending)
    }
}
