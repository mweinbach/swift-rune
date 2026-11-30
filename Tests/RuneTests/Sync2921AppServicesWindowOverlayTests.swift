import Foundation
import Testing
#if os(macOS)
import AppKit
import QuartzCore
#endif
@testable import Rune

@Suite("Sync2921AppServicesWindowOverlayTests")
struct Sync2921AppServicesWindowOverlayTests {

    // MARK: - AppIconChoice, DisplayWatch, DisplayQueueRegistry (PlatformCommon + DesktopDisplays)

    @Test("AppIconChoice selects light/dark bytes and DisplayWatch diffs Removed -> Changed -> Added")
    func appIconAndDisplayWatch() {
        let lightBytes = Data([1, 2, 3])
        let darkBytes = Data([4, 5, 6])
        let pair = AppIconChoice.pair(light: lightBytes, dark: darkBytes)
        #expect(pair.shown(dark: false) == lightBytes)
        #expect(pair.shown(dark: true) == darkBytes)
        #expect(AppIconChoice.bundle.shown(dark: true) == nil)
        #expect(AppIconChoice.image(lightBytes).shown(dark: true) == lightBytes)

        let d1 = DisplayInfo(id: RuneDisplayId(native: .other(1)), name: "Main", position: (0, 0), size: (2560, 1440), scale: 2.0, primary: true)
        let d2 = DisplayInfo(id: RuneDisplayId(native: .other(2)), name: "Side", position: (2560, 0), size: (1920, 1080), scale: 1.0, primary: false)
        let d1Moved = DisplayInfo(id: RuneDisplayId(native: .other(1)), name: "Main", position: (0, 0), size: (3000, 2000), scale: 2.0, primary: true)
        let d3 = DisplayInfo(id: RuneDisplayId(native: .other(3)), name: "Third", position: (3000, 0), size: (1920, 1080), scale: 1.0, primary: false)

        var watch = DisplayWatch()
        let seedDiff = watch.seedFromFirstRead(initial: [d1, d2], firstRead: [d1Moved, d3])
        #expect(seedDiff == [.removed(d2), .changed(d1Moved), .added(d3)])
        // Identical snapshot yields empty diff.
        #expect(watch.applySnapshot([d1Moved, d3]).isEmpty)
    }

    @Test("DisplayQueueRegistry dispatches pending watches, tolerates self-unregister, and blocks after closeAll")
    func displayQueueRegistryLifecycle() {
        let reg = DisplayQueueRegistry()
        var fired = 0
        var selfWatch: DisplayQueueWatch? = nil
        selfWatch = reg.register(
            pending: { true },
            dispatch: {
                fired += 1
                selfWatch?.cancel()
            }
        )
        #expect(reg.hasWatches())
        reg.dispatchPending()
        #expect(fired == 1)
        #expect(!reg.hasWatches())

        reg.closeAll()
        let postClose = reg.register(pending: { true }, dispatch: { fired += 10 })
        #expect(postClose.id == 0)
        reg.dispatchPending()
        #expect(fired == 1)
        reg.reopenForRun()
        let afterReopen = reg.register(pending: { true }, dispatch: { fired += 1 })
        #expect(afterReopen.id != 0)
        reg.dispatchPending()
        #expect(fired == 2)
        afterReopen.cancel()
    }

    // MARK: - WindowSizeLimits, AspectRatio, Document, AppId, MacCollectionBehavior, WindowPlacement, WindowHandle

    @Test("planSizeLimitOps never leaves min > max and sanitizeAspectRatio rejects invalid inputs")
    func sizeLimitsAndAspectRatio() {
        // Increasing min above old max -> update max first, then min.
        let opsUp = planSizeLimitOps(prev: ((100, 100), (400, 400)), next: ((500, 500), (900, 900)))
        #expect(opsUp == [.max((900, 900)), .min(500, 500)])

        // Decreasing max below old min -> update min first, then max.
        let opsDown = planSizeLimitOps(prev: ((500, 500), (900, 900)), next: ((100, 100), (300, 300)))
        #expect(opsDown == [.min(100, 100), .max((300, 300))])

        // Crossing on opposite axes -> clear max, set min, set max.
        let opsCross = planSizeLimitOps(prev: ((400, 100), (600, 200)), next: ((100, 300), (300, 500)))
        #expect(opsCross == [.max(nil), .min(100, 300), .max((300, 500))])

        // Aspect ratio & document helpers.
        #expect(sanitizeAspectRatio((16, 9))?.0 == 16)
        #expect(sanitizeAspectRatio((0, 9)) == nil)
        #expect(sanitizeAspectRatio((.nan, 9)) == nil)
        #expect(normalizeRepresentedFile("") == nil)
        #expect(representedFileTitle("/Users/demo/notes.md") == "notes.md")
        #expect(representedPathIsDir("/Users/demo/folder/") == true)
        #expect(effectiveAppId(window: "  ", process: "dev.rune.demo") == "dev.rune.demo")
        #expect(effectiveAppId(window: "dev.rune.win", process: "dev.rune.demo") == "dev.rune.win")

        // MacCollectionBehavior sanitizer clears canJoinAllSpaces when combined with moveToActiveSpace.
        let both = MacCollectionBehavior.canJoinAllSpaces | MacCollectionBehavior.moveToActiveSpace
        let sanitized = MacCollectionBehavior.sanitize(both)
        #expect((sanitized & MacCollectionBehavior.moveToActiveSpace) != 0)
        #expect((sanitized & MacCollectionBehavior.canJoinAllSpaces) == 0)
        #expect((MacCollectionBehavior.launcherPanel & MacCollectionBehavior.canJoinAllSpaces) == 0)
    }

    @Test("WindowPlacement logical helpers, PlacementWatch, GeometryWatch, and WindowHandle extended queue")
    func placementGeometryAndWindowHandleExtensions() {
        let p = WindowPlacement(
            position: (200, 400),
            contentPosition: (200, 440),
            contentSize: (1600, 1000),
            scale: 2.0,
            workArea: ((0, 50), (2560, 1390))
        )
        #expect(p.logicalPosition().0 == 100.0 && p.logicalPosition().1 == 200.0)
        #expect(p.logicalContentSize().0 == 800.0 && p.logicalContentSize().1 == 500.0)
        let wa = p.logicalWorkArea()
        #expect(wa?.0.1 == 25.0 && wa?.1.0 == 1280.0)

        var pw = PlacementWatch()
        #expect(pw.pollIfWatched(watches: true) { p } == nil) // not dirty
        pw.markDirty()
        #expect(pw.pollIfWatched(watches: true) { p } == p)
        pw.markDirty()
        #expect(pw.pollIfWatched(watches: true) { p } == nil) // unchanged

        var gw = GeometryWatch()
        let g1 = WindowGeometry(physicalSize: (800, 600), scaleFactor: 2.0, hasOutput: true, maximized: false, fullScreen: false)
        #expect(gw.observe(g1, initial: true) == g1)
        #expect(gw.observe(g1, initial: false) == nil)
        let g2 = WindowGeometry(physicalSize: (1000, 600), scaleFactor: 2.0, hasOutput: true, maximized: false, fullScreen: false)
        #expect(gw.observe(g2, initial: false) == g2)

        // Headless WindowHandle extended requests record cleanly.
        let handle = WindowHandle(title: "Test")
        handle.setColorScheme(.dark)
        handle.setWindowBackdrop(.mica)
        handle.setResizeAnchor(.bottomRight)
        handle.setSizeLimits(min: (320, 240), max: (1280, 960))
        handle.setAspectRatio((16, 9))
        handle.setAspectRatio(nil)
        handle.setFullScreen(true)
        let reqs = handle.takeExtendedHeadless()
        #expect(reqs.count == 7)
        #expect(reqs[0] == .setColorScheme(.dark))
        #expect(reqs[2] == .setResizeAnchor(.bottomRight))
        #expect(reqs[6] == .setFullScreen(true))
    }

    // MARK: - WindowFrame ResizeAnchor & Clamping (WindowFrame.swift)

    @Test("WindowFrame.target preserves ResizeAnchor corner and clamps inside visible work area")
    func windowFrameResizeAnchorAndClamp() {
        let current: [Float] = [200, 200, 400, 300]
        let visible: [Float] = [0, 0, 1440, 900]
        // Bottom-right anchor keeps right=600, bottom=500 when growing to 500x350 -> origin=(100, 150).
        let br = WindowFrame.target(
            current: current,
            outer: (500, 350),
            minOuter: (200, 150),
            center: false,
            visible: visible,
            anchor: .bottomRight
        )
        #expect(br == [100, 150, 500, 350])

        // Center anchor keeps center (400, 350) when growing to 600x400 -> origin=(100, 150).
        let center = WindowFrame.target(
            current: current,
            outer: (600, 400),
            minOuter: (200, 150),
            center: false,
            visible: visible,
            anchor: .center
        )
        #expect(center == [100, 150, 600, 400])

        // Clamping keeps frame inside visible area.
        let clamped = WindowFrame.clampOuterToVisible(outer: (1200, 700), minOuter: (200, 150), visibleSize: (visible[2], visible[3]))
        #expect(clamped.0 <= visible[2])
        #expect(clamped.1 <= visible[3])
    }

    // MARK: - DisplayLinkCore & Lifecycle State Machines (PlatformCommon + WindowLifecycleMachines)

    @Test("DisplayLinkCore coasts ~150ms, admits urgent input once, and respects thermal/low-power steering")
    func displayLinkCorePacing() {
        var core = DisplayLinkCore(period: 1.0 / 120.0)
        #expect(core.state == .stopped)
        #expect(core.start() == [.startLink])
        #expect(core.state == .active)

        // First immediate frame after idle returns .now.
        let opp1 = core.claim(tick: nil, now: 10.0)
        #expect(opp1 == .now)

        // Transition to coasting instead of stopping immediately when idle.
        _ = core.coast()
        if case .coasting(let ticks) = core.state {
            #expect(ticks >= DisplayLinkConstants.keepAliveMinTicks)
        } else {
            Issue.record("expected coasting state")
        }

        // Urgent admission bypasses .wait once via .urgentNow.
        var admission: UrgentAdmission = .idle
        #expect(stepUrgentAdmission(state: &admission, event: .request).isEmpty)
        #expect(admission == .armed)
        #expect(stepUrgentAdmission(state: &admission, event: .consume) == [.admitOnce])
        #expect(admission == .idle)
        #expect(stepUrgentAdmission(state: &admission, event: .consume).isEmpty)

        // Thermal & unfocused steering cap effective period.
        core.setThermal(.serious)
        core.setFocused(false)
        core.setUnfocusedFPS(15)
        #expect(core.framePeriod(at: 20.0) >= 1.0 / 15.0 - 1e-6)
        core.noteInput(at: 20.0)
        #expect(core.steering.isSteered(at: 20.1))
        core.setFocused(false)
        #expect(!core.steering.isSteered(at: 20.1))
    }

    @Test("WindowTimerFrame, FrameHoldState, HeapTrimState, HiddenDrawableState, PollPace, GpuRetire, Reopen, PanicTrap")
    func lifecycleMachinesParity() {
        // WindowTimerFrame decide & quiet.
        var timerFrame = WindowTimerFrame()
        timerFrame.askedQuiet(now: 1.0)
        #expect(timerFrame.takeQuiet() == true)  // consumes quietPending once
        #expect(timerFrame.takeQuiet() == false) // second take returns false
        timerFrame.drawn()

        // FrameHoldState.
        var hold: FrameHoldState = .idle
        let armFx = stepFrameHold(state: &hold, event: .arm(asked: 0.2, canHold: true, now: 1.0))
        #expect(armFx.isEmpty)
        #expect(hold.isHolding)
        let tickFx = stepFrameHold(state: &hold, event: .tick(now: 1.25))
        #expect(tickFx == [.requestRedraw])
        #expect(!hold.isHolding)
        // mergeHoldDuration preserves the shorter hold so earlier wakeups are not delayed.
        #expect(mergeHoldDuration(current: 0.1, asked: 0.3) == 0.1)
        #expect(mergeHoldDuration(current: 0.3, asked: 0.1) == 0.1)

        // HeapTrimState + env guard.
        #expect(envAllowsHeapTrim(nil) == true)
        #expect(envAllowsHeapTrim("0") == false)
        #expect(envAllowsHeapTrim("off") == false)
        var trim: HeapTrimState = .idle(lastDone: nil)
        #expect(stepHeapTrim(state: &trim, event: .rested(now: 5.0)) == [.trim])
        #expect(trim == .running)
        _ = stepHeapTrim(state: &trim, event: .finished(now: 5.5))
        // Within 30s min gap -> no trim.
        #expect(stepHeapTrim(state: &trim, event: .rested(now: 20.0)).isEmpty)
        // Past 30s min gap -> trims again.
        #expect(stepHeapTrim(state: &trim, event: .rested(now: 36.0)) == [.trim])

        // HiddenDrawableState shrink/restore.
        var hiddenDrawable: HiddenDrawableState = .full
        #expect(hiddenDrawable.step(.hide) == [.shrink])
        #expect(hiddenDrawable.step(.hide).isEmpty)
        #expect(hiddenDrawable.step(.wake) == [.restore])
        #expect(HiddenDrawableState.shouldShrinkWindow(launcher: false, releaseGpu: false) == true)

        // VSyncGrid & PollPace.
        let grid = VSyncGrid(timebase: 0.0, interval: 1.0 / 60.0)
        let tick = PollPaceConstants.nextTick(after: 0.010, grid: grid)
        #expect(abs(tick - (1.0 / 60.0)) < 1e-6)
        var pace: PollPace = .idle
        let paceFx = pace.step(.sync(now: 0.0, active: true, polled: 0.0, due: 0.005))
        #expect(paceFx == [.sampleGrid(polled: 0.0, due: 0.005)])

        // GpuRetireState.
        var retire: GpuRetireState = .idle
        _ = retire.step(.busy(now: 10.0))
        #expect(retire.deadline != nil)
        #expect(retire.step(.due(now: 10.020, completed: false)) == [.pollNow])
        _ = retire.step(.finished)
        #expect(retire == .idle)

        // ReopenState remembers restored size/position across hide/reopen.
        var reopen = ReopenState(initial: .normal)
        reopen.seedInitial(position: .physical(100, 200), size: .logical(800, 600))
        let plan = reopen.createPlan(resizable: true, panel: false)
        #expect(plan.size == .logical(800, 600))
        #expect(plan.position == .physical(100, 200))

        // PanicTrap captures thrown error once.
        enum TestErr: Error, Sendable { case boom }
        var trap = PanicTrap()
        var tripped = false
        trap.guardBlock(onError: { tripped = true }) {
            throw TestErr.boom
        }
        #expect(tripped)
        #expect(trap.take() != nil)
        #expect(trap.take() == nil)
    }

    // MARK: - macOS Chrome Full-Screen State Machine & Zoom Press Guard (HostChromeSyncMacOS + MacOSInputArrival)

    @Test("MacOSFullScreenState flips at WillEnter/WillExit and computes revealedTopInset accurately")
    func macOSFullScreenAndZoomGuard() {
        var fs: MacOSFullScreenState = .windowed
        #expect(!fs.isFullScreen)
        #expect(stepMacOSFullScreen(&fs, .willEnter) == [.redraw])
        #expect(fs == .entering)
        #expect(fs.isFullScreen)
        #expect(MacOSChromeLogic.toggleTarget(state: fs, isPanel: false) == false)
        #expect(MacOSChromeLogic.toggleTarget(state: fs, isPanel: true) == nil)
        #expect(stepMacOSFullScreen(&fs, .didEnter) == [.redraw])
        #expect(fs == .fullScreen)

        // Detached full-screen titlebar overlapping top 60pt of a 900pt-tall window.
        let sample = MacOSChromeLogic.TopInsetSample(
            windowFrame: [0, 0, 1440, 900],
            contentLayoutRect: [0, 0, 1440, 900],
            hasDetachedTitlebarWindow: true,
            detachedTitlebarRect: [0, 840, 1440, 36],
            menuBarHeight: 24
        )
        #expect(MacOSChromeLogic.revealedTopInset(state: .fullScreen, styleMaskFullScreen: true, sample: sample) == 60.0)
        // Outside settled fullScreen -> 0.
        #expect(MacOSChromeLogic.revealedTopInset(state: .entering, styleMaskFullScreen: true, sample: sample) == 0.0)

        #expect(stepMacOSFullScreen(&fs, .willExit) == [.redraw])
        #expect(fs == .exiting)
        #expect(!fs.isFullScreen)
        #expect(stepMacOSFullScreen(&fs, .didExit) == [.redraw])
        #expect(fs == .windowed)

        // Double-click action ignores panels.
        #expect(MacOSChromeLogic.doubleClickAction(setting: "Minimize", isPanel: false) == .minimize)
        #expect(MacOSChromeLogic.doubleClickAction(setting: "Minimize", isPanel: true) == .none)

        // Zoom press guard drops stale presses up to cutoff and allows newer presses.
        var zoomGuard = MacOSZoomPressGuard()
        zoomGuard.markZoomCompleted(at: 42.5)
        #expect(zoomGuard.shouldDropPress(eventTimestamp: 42.4) == true)
        #expect(zoomGuard.shouldDropPress(eventTimestamp: 42.5) == true)
        #expect(zoomGuard.shouldDropPress(eventTimestamp: 42.6) == false)
        #expect(zoomGuard.shouldDropPress(eventTimestamp: 42.0) == false) // cleared once passed
    }

    // MARK: - Overlay Sizing, AfterHidden, Pointer Injection, Key Hold, & OverlayHandle (OverlayKeys + OverlayPresence + DesktopIntegration)

    @Test("OverlaySizing, WaylandOverlayResize, stepOverlayAfterHidden, OverlayPointerQueue/Ownership, and OverlayKeys")
    func overlayStateMachinesParity() {
        // OverlayKeys: exclusive takes keys; layer key hold updates cleanly.
        #expect(OverlayKeyPolicy.exclusive.takesKeys)
        #expect(OverlayKeys.canTakeKeys(.exclusive))
        #expect(!OverlayKeyPolicy.none.takesKeys)

        let hold = OverlayKeys.nextKeyHold(wasHeld: false, willShow: true, policy: .exclusive, request: .take)
        #expect(hold == .held)
        let released = OverlayKeys.nextKeyHold(wasHeld: true, willShow: true, policy: .exclusive, request: .release)
        #expect(released == .released)

        // OverlayPointerState: wantsPointerPolling requires non-empty regions (#1507).
        let ptrState = OverlayPointerState(input: .regions)
        #expect(!ptrState.wantsPointerPolling)
        ptrState.regions = [MotionRect.fromXYWH(0, 0, 100, 40)]
        #expect(ptrState.wantsPointerPolling)

        // OverlaySizing: fitContentHeight rounds up to device pixels and clamps.
        let cfg = OverlaySizingConfig(mode: .fitHeight, minSize: (100, 40), maxSize: (500, 300))
        let resolved = OverlaySizing.resolveContentSize(
            config: cfg,
            placement: .edge(.top, margin: 12),
            fixedSize: (320, 120),
            measured: (250, 88.2),
            workArea: (1440, 900),
            scale: 2.0
        )
        #expect(resolved.0 == 320.0) // width stays fixed in fitHeight
        #expect(resolved.1 == 88.5)  // ceil(88.2 * 2) / 2 == 88.5

        // WaylandOverlayResize holds resize until configure arrives.
        var wlResize: WaylandOverlayResize = .ready
        #expect(wlResize.step(.requestResize(width: 400, height: 200)) == [.commitAndHold(width: 400, height: 200)])
        #expect(wlResize.isPending)
        #expect(wlResize.step(.configured(width: 400, height: 200)) == [.applyConfigured(width: 400, height: 200)])
        #expect(!wlResize.isPending)

        // stepOverlayAfterHidden fires once hide completes across a turn boundary.
        var afterPhase: OverlayAfterHiddenPhase = .idle
        #expect(stepOverlayAfterHidden(phase: &afterPhase, event: .queued(hidden: false, usesSync: false)).isEmpty)
        #expect(afterPhase == .waitingForHide)
        #expect(stepOverlayAfterHidden(phase: &afterPhase, event: .hidden(usesSync: false, surfaceDestroyed: false)) == [.wake])
        #expect(stepOverlayAfterHidden(phase: &afterPhase, event: .newTurn).isEmpty)
        #expect(stepOverlayAfterHidden(phase: &afterPhase, event: .aboutToWaitHidden) == [.runCallbacks])
        #expect(afterPhase == .idle)

        // OverlayPointerQueue coalesces consecutive moves and preserves down/up.
        var pQueue = OverlayPointerQueue()
        pQueue.push(.move(x: 1, y: 2, mods: .none))
        pQueue.push(.move(x: 3, y: 4, mods: .none))
        pQueue.push(.down(x: 3, y: 4, button: .primary, mods: .none))
        let drained = pQueue.drain()
        #expect(drained.count == 2)
        #expect(drained[0] == .move(x: 3, y: 4, mods: .none))

        // OverlayPointerOwnership prevents interleaving during button capture.
        var own: OverlayPointerOwnership = .idle
        #expect(own.step(.down(source: .injected, button: .primary)) == [.dispatch])
        #expect(own.capturedByInjected)
        #expect(own.step(.move(.native)).isEmpty)
        #expect(own.step(.up(source: .injected, button: .primary)) == [.dispatch])
        #expect(!own.capturedByInjected)

        // overlayScreenToLocal converts physical screen pixels to logical overlay points.
        let local = overlayScreenToLocal(transform: ((100, 200), 2.0), screenPx: (200, 260))
        #expect(local?.0 == 50.0 && local?.1 == 30.0)
    }

    @Test("OverlayHandle close, afterHidden, sendPointer, screenToLocal, releaseKeys, and onAvailability")
    func overlayHandleNewApis() {
        struct S {
            var clicks = 0
            var availableHistory: [OverlayAvailability] = []
        }
        let spec = OverlaySpec<S>(
            name: "test-overlay",
            size: Vec2(200, 100),
            makeState: { S() },
            view: { _, _ in el().size(200, 100) }
        )
        let configured = ConfiguredOverlay(spec: spec)
            .sizing(.fitHeight)
            .minSize((100, 40))
            .maxSize((400, 300))
            .windowBackdrop(.blur)
            .macosColorSpace(.unmanaged)
            .wideColor(true)
            .vsync(false)
            .frameLatency(2)
            .onAvailability { state, avail, _ in
                state.availableHistory.append(avail)
            }

        #expect(configured.options.contentSizing == .fitHeight)
        #expect(configured.options.windowBackdrop == .blur)
        #expect(configured.options.macosColorSpace == .unmanaged)
        #expect(configured.options.wideColor == true)
        #expect(configured.options.vsync == false)
        #expect(configured.options.frameLatency == 2)

        let handle = OverlayHandle(configured: configured)
        // Availability fires only on transitions (starts .pending -> .unavailable -> .available).
        handle.setAvailability(.unavailable)
        handle.setAvailability(.unavailable)
        handle.setAvailability(.available)
        let history = handle.readState { $0.availableHistory }
        #expect(history == [.unavailable, .available])

        // screenToLocal via published screen transform.
        handle.publishScreenTransform(((100, 200), 2.0))
        let localPt = handle.screenToLocal((150, 260))
        #expect(localPt?.0 == 25.0 && localPt?.1 == 30.0)

        // sendPointer + drainInjectedPointers.
        handle.sendPointer(.move(x: 10, y: 20, mods: .none))
        #expect(handle.drainInjectedPointers(at: 0.1) == 1)

        // afterHidden fires once hidden turn completes.
        let lock = NSLock()
        nonisolated(unsafe) var firedHidden = false
        handle.afterHidden { lock.withLock { firedHidden = true } }
        handle.hide()
        handle.flushAfterHiddenTurn()
        #expect(lock.withLock { firedHidden })

        // close() prevents further updates.
        handle.close()
        handle.update { s in s.clicks += 1 }
        #expect(handle.readState { $0.clicks } == 0)
    }

    // MARK: - frameLatency + MacOSLaunchDrawables + MacDisplayWatch regression tests

    @Test("App.frameLatency clamps to 1...2; latency 1 stays at 2 drawables before/after settle and default/2 caps 2 -> 3")
    @MainActor
    func frameLatencyAndLaunchDrawablesCap() {
        struct S {}
        let base = App(state: S()) { _, _ in el() }
        #expect(base.frameLatencyValue == nil)
        #expect(base.frameLatency(0).frameLatencyValue == 1)
        #expect(base.frameLatency(1).frameLatencyValue == 1)
        #expect(base.frameLatency(2).frameLatencyValue == 2)
        #expect(base.frameLatency(5).frameLatencyValue == 2)

        #if os(macOS)
        // frameLatency(1): configurePresent -> 2 drawables, launch cap keeps 2, settle keeps 2.
        let lowLatencyLayer = CAMetalLayer()
        var lowLaunch = MacOSLaunchDrawables()
        MacOSMetalLayerSurface.configurePresent(lowLatencyLayer, vsync: true, frameLatency: 1)
        #expect(lowLatencyLayer.maximumDrawableCount == 2)
        lowLaunch.cap(lowLatencyLayer)
        #expect(lowLatencyLayer.maximumDrawableCount == 2)
        lowLaunch.submitted(to: lowLatencyLayer, visible: true, idle: true, at: 1.0)
        #expect(lowLatencyLayer.maximumDrawableCount == 2)

        // Default / frameLatency(2): configurePresent -> 3 drawables, launch cap -> 2, settle restores -> 3.
        let defaultLayer = CAMetalLayer()
        var defaultLaunch = MacOSLaunchDrawables()
        MacOSMetalLayerSurface.configurePresent(defaultLayer, vsync: false, frameLatency: 2)
        #expect(defaultLayer.displaySyncEnabled == false)
        #expect(defaultLayer.maximumDrawableCount == 3)
        defaultLaunch.cap(defaultLayer)
        #expect(defaultLayer.maximumDrawableCount == 2)
        defaultLaunch.submitted(to: defaultLayer, visible: true, idle: false, at: 1.0)
        #expect(defaultLayer.maximumDrawableCount == 2)
        defaultLaunch.submitted(to: defaultLayer, visible: true, idle: true, at: 1.1)
        #expect(defaultLayer.maximumDrawableCount == 3)
        #endif
    }

    #if os(macOS)
    @Test("MacDisplayWatch coalesces until clearQueued and delivers multiple notifications across clearQueued cycles")
    func macDisplayWatchMultipleDeliveries() {
        let center = NotificationCenter()
        let lock = NSLock()
        nonisolated(unsafe) var deliveries = 0
        let watch = MacDisplayWatch(notificationCenter: center) {
            lock.withLock { deliveries += 1 }
        }
        defer { watch.stop() }

        // Two rapid notifications coalesce to one callback while queued.
        center.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        center.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        #expect(lock.withLock { deliveries } == 1)

        // Clearing queued right before sampling re-arms the watch for subsequent display changes.
        watch.clearQueued()
        center.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        #expect(lock.withLock { deliveries } == 2)

        watch.clearQueued()
        center.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        #expect(lock.withLock { deliveries } == 3)
    }
    #endif
}
