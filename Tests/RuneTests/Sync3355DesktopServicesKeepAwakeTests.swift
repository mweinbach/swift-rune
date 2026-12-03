import Foundation
import Testing
@testable import Rune

// Ports `crates/rune/src/platform/idle_inhibit/tests.rs` (commit `38695c064`) plus Swift-side
// controller / backend seam coverage. No test acquires a real OS power assertion: every backend
// here is injected.

private typealias KA = KeepAwake

private func effects(_ state: inout KA.State, _ event: KA.Event) -> [KA.Effect] {
    Array(KA.step(state: &state, event: event))
}

private func rcEffects(_ state: inout KA.RefCountState, _ event: KA.RefCountEvent) -> [KA.RefCountEffect] {
    Array(KA.stepRefCount(state: &state, event: event))
}

/// Counting backend standing in for IOKit / SetThreadExecutionState / D-Bus.
private final class FakeBackend: KeepAwakeBackend, @unchecked Sendable {
    final class Hold: KeepAwakeHold {
        let owner: FakeBackend
        var released = false
        init(owner: FakeBackend) { self.owner = owner }
        func release() {
            guard !released else { return }
            released = true
            owner.lock.withLock { owner.releases += 1; owner.live -= 1 }
        }
        deinit { release() }
    }

    let lock = NSLock()
    var acquires = 0
    var releases = 0
    var live = 0
    var fail = false
    var lastRequestReason: String?
    var lastSurfaceWasWayland = false

    func acquire(_ request: KeepAwakeRequest) -> Result<any KeepAwakeHold, KeepAwakeError> {
        lock.withLock {
            lastRequestReason = request.reason
            if case .wayland = request.surface { lastSurfaceWasWayland = true } else { lastSurfaceWasWayland = false }
        }
        if lock.withLock({ fail }) { return .failure(KeepAwakeError("fake unavailable")) }
        lock.withLock { acquires += 1; live += 1 }
        return .success(Hold(owner: self))
    }
}

@Suite("Sync3355 desktop services: keep_awake")
struct Sync3355DesktopServicesKeepAwakeTests {
    // MARK: machine.rs (`idle_inhibit/tests.rs`)

    @Test func keepAwakeStateDefaultHiddenOffAndShowStaysIdle() {
        var state = KA.State.default
        #expect(!state.requested)
        #expect(!state.isInhibiting)
        #expect(!state.isShown)

        #expect(effects(&state, .shown).isEmpty)
        #expect(state == .shownIdle(requested: false))
        #expect(state.isShown)
        #expect(!state.isInhibiting)

        // Idempotent disable while idle emits nothing.
        #expect(effects(&state, .setRequested(false)).isEmpty)
        #expect(effects(&state, .hidden).isEmpty)
        #expect(state == .hidden(requested: false))
    }

    @Test func keepAwakeStateToggleOnOffAndIdempotentWhileShown() {
        var state = KA.State(requested: false)
        #expect(effects(&state, .shown).isEmpty)

        #expect(effects(&state, .setRequested(true)) == [.acquire])
        #expect(state == .inhibiting)
        #expect(state.requested)
        #expect(state.isInhibiting)

        // Repeated enable or redundant Shown while inhibiting is idempotent.
        #expect(effects(&state, .setRequested(true)).isEmpty)
        #expect(effects(&state, .shown).isEmpty)
        #expect(state == .inhibiting)

        #expect(effects(&state, .setRequested(false)) == [.release])
        #expect(state == .shownIdle(requested: false))
        #expect(!state.requested)
        #expect(!state.isInhibiting)

        // Repeated disable emits no second Release.
        #expect(effects(&state, .setRequested(false)).isEmpty)
    }

    @Test func keepAwakeStateToggleWhileHiddenAcquiresOnShowAndReleasesOnHide() {
        var state = KA.State(requested: true)
        #expect(state.requested)
        #expect(!state.isInhibiting)

        // Toggling off and back on while hidden emits no platform effects.
        #expect(effects(&state, .setRequested(false)).isEmpty)
        #expect(!state.requested)
        #expect(effects(&state, .setRequested(true)).isEmpty)
        #expect(state.requested)

        // Showing acquires once.
        #expect(effects(&state, .shown) == [.acquire])
        #expect(state.isInhibiting)

        // Hiding releases once and remembers requested = true.
        #expect(effects(&state, .hidden) == [.release])
        #expect(state == .hidden(requested: true))

        // Second hide is idempotent.
        #expect(effects(&state, .hidden).isEmpty)

        // Re-showing re-acquires the hold.
        #expect(effects(&state, .shown) == [.acquire])
        #expect(state == .inhibiting)
    }

    @Test func keepAwakeStateDropReleasesActiveHoldAndNoopWhenInactive() {
        var active = KA.State(requested: true)
        #expect(effects(&active, .shown) == [.acquire])
        #expect(effects(&active, .drop) == [.release])
        #expect(active == .hidden(requested: false))
        // Second drop emits nothing.
        #expect(effects(&active, .drop).isEmpty)

        var hiddenRequested = KA.State(requested: true)
        #expect(effects(&hiddenRequested, .drop).isEmpty)
        #expect(hiddenRequested == .hidden(requested: false))
    }

    @Test func keepAwakeStateAcquireFailureFailsSoftWithoutSpuriousRelease() {
        var state = KA.State(requested: true)
        #expect(effects(&state, .shown) == [.acquire])
        #expect(effects(&state, .acquireFailed).isEmpty)
        #expect(state == .shownIdle(requested: true))
        #expect(state.requested)
        #expect(!state.isInhibiting)

        // Repeated enable while already requested does not retry-spam.
        #expect(effects(&state, .setRequested(true)).isEmpty)
        // Disabling or hiding after a soft failure emits no Release.
        #expect(effects(&state, .hidden).isEmpty)
        #expect(state == .hidden(requested: true))
        // Re-showing tries once again cleanly.
        #expect(effects(&state, .shown) == [.acquire])
        #expect(effects(&state, .acquireFailed).isEmpty)
        #expect(effects(&state, .setRequested(false)).isEmpty)
        #expect(state == .shownIdle(requested: false))
        // Re-enabling after turning off tries again.
        #expect(effects(&state, .setRequested(true)) == [.acquire])
    }

    @Test func keepAwakeRefcountTwoWindowsHoldUntilLastReleases() {
        var rc = KA.RefCountState.idle
        #expect(rc.count == 0)

        // Window A enables: 0 -> 1 engages OS hold.
        #expect(rcEffects(&rc, .acquire) == [.engage])
        #expect(rc.count == 1)

        // Window B enables: 1 -> 2 keeps existing OS hold without redundant Engage.
        #expect(rcEffects(&rc, .acquire).isEmpty)
        #expect(rc.count == 2)

        // Window A closes: 2 -> 1 must NOT disengage OS hold while Window B stays awake.
        #expect(rcEffects(&rc, .release).isEmpty)
        #expect(rc.count == 1)

        // Window B disables: 1 -> 0 disengages OS hold cleanly.
        #expect(rcEffects(&rc, .release) == [.disengage])
        #expect(rc == .idle)
        #expect(rc.count == 0)
    }

    @Test func keepAwakeRefcountAcquireFailedRollsBackAndSpuriousReleaseIsNoop() {
        var rc = KA.RefCountState.idle
        #expect(rcEffects(&rc, .release).isEmpty)
        #expect(rcEffects(&rc, .acquireFailed).isEmpty)

        #expect(rcEffects(&rc, .acquire) == [.engage])
        #expect(rc.count == 1)
        #expect(rcEffects(&rc, .acquireFailed).isEmpty)
        #expect(rc == .idle)

        // Next attempt engages cleanly again.
        #expect(rcEffects(&rc, .acquire) == [.engage])
        #expect(rc.count == 1)
    }

    @Test func keepAwakeWin32ExecutionStateFlags() {
        #expect(KA.executionStateFlags(true) == KA.esContinuous | KA.esDisplayRequired | KA.esSystemRequired)
        #expect(KA.executionStateFlags(true) == 0x8000_0003)
        #expect(KA.executionStateFlags(false) == KA.esContinuous)
        #expect(KA.executionStateFlags(false) == 0x8000_0000)
    }

    /// `keep_awake_win32_guard_refcount_acquire_and_drop`, with `SetThreadExecutionState` injected
    /// so it runs on every platform.
    @Test func keepAwakeWin32GuardRefcountAcquireAndDrop() throws {
        let calls = LockedBox<[UInt32]>([])
        let holds = Win32ExecutionStateHolds(setState: { flags in
            calls.mutate { $0.append(flags) }
            return 0x8000_0000
        }, threadID: { 7 })

        #expect(holds.threadRefCount() == 0)
        let g1 = try holds.acquire().get()
        #expect(holds.threadRefCount() == 1)
        var g2: (any KeepAwakeHold)? = try holds.acquire().get()
        #expect(holds.threadRefCount() == 2)
        #expect(calls.value == [0x8000_0003])

        // Releasing g1 drops count to 1; releasing again is idempotent.
        g1.release()
        #expect(holds.threadRefCount() == 1)
        g1.release()
        #expect(holds.threadRefCount() == 1)

        // Dropping g2 brings count back to 0 and clears SetThreadExecutionState.
        g2 = nil
        _ = g2
        #expect(holds.threadRefCount() == 0)
        #expect(calls.value == [0x8000_0003, 0x8000_0000])
    }

    @Test func keepAwakeWin32EngageFailureRollsBack() {
        let holds = Win32ExecutionStateHolds(setState: { _ in 0 }, threadID: { 1 })
        guard case .failure(let error) = holds.acquire() else {
            Issue.record("expected failure")
            return
        }
        #expect(error.message == "SetThreadExecutionState failed")
        #expect(holds.threadRefCount() == 0)
    }

    // MARK: Tx / runtime host state (`keep_awake_tx_latches_merges_last_wins_and_updates_cx`)

    @Test func keepAwakeTxLatchesMergesLastWins() {
        var tx = Tx()
        #expect(tx.keepAwakeRequest == nil)
        tx.setKeepAwake(true)
        tx.setKeepAwake(false)
        tx.setKeepAwake(true)
        #expect(tx.keepAwakeRequest == true)

        var host = KeepAwakeRuntimeState()
        #expect(!host.requested)
        #expect(host.windowRequest == nil)
        let latched = host.latch(tx)
        #expect(latched)
        #expect(host.requested)
        let taken = host.takeWindowRequest()
        #expect(taken == true)
        #expect(host.windowRequest == nil)
        let latchedEmpty = host.latch(Tx())
        #expect(!latchedEmpty)
        #expect(host.requested)

        var base = Tx()
        base.setKeepAwake(true)
        var next = Tx()
        next.setKeepAwake(false)
        base.merge(next)
        #expect(base.keepAwakeRequest == false)

        // A merged Tx without a request keeps the earlier one.
        base.merge(Tx())
        #expect(base.keepAwakeRequest == false)

        // `RuntimeCore::set_keep_awake` reports changes only.
        var seeded = KeepAwakeRuntimeState()
        let same = seeded.setRequested(false)
        let changedOn = seeded.setRequested(true)
        let repeated = seeded.setRequested(true)
        #expect(!same)
        #expect(changedOn)
        #expect(!repeated)
        #expect(seeded.requested)
        #expect(seeded.windowRequest == nil)
    }

    // MARK: App / WindowSpec (`keep_awake_app_and_window_spec_builders_default_off_and_set`)

    @Test func keepAwakeAppAndWindowSpecBuildersDefaultOffAndSet() {
        let app = App(title: "Wall", size: Vec2(640, 480), dark: false, state: 0) { _, _ in el() }
        #expect(!app.keepAwakeValue)
        let on = app.keepAwake(true)
        #expect(on.keepAwakeValue)
        #expect(AppWindowSpec(app: on).keepAwakeValue)
        #expect(!AppWindowSpec(app: app).keepAwakeValue)

        let spec = AppWindowSpec(app: app, key: "wall").keepAwake(true)
        #expect(spec.keepAwakeValue)
        #expect(!spec.keepAwake(false).keepAwakeValue)
    }

    // MARK: Runtime + Cx (`keep_awake_tx_latches_merges_last_wins_and_updates_cx`)

    @Test func keepAwakeTxLatchesIntoRuntimeAndCxObserves() {
        let observed = LockedBox<[Bool]>([])
        let rt = Runtime(state: 0, viewport: Vec2(320, 240), systemDark: true) { _, cx in
            let awake = cx.keepAwake()
            observed.mutate { if $0.last != awake { $0.append(awake) } }
            return el()
        }
        #expect(!rt.keepAwake)
        #expect(rt.takeWindowKeepAwake() == nil)

        rt.frame(at: 0)
        rt.update { _, tx in
            tx.setKeepAwake(true)
            tx.setKeepAwake(false)
            tx.setKeepAwake(true)
        }
        #expect(rt.keepAwake)
        #expect(rt.takeWindowKeepAwake() == true)
        #expect(rt.takeWindowKeepAwake() == nil)
        rt.frame(at: 0.016)
        rt.update { _, tx in tx.setKeepAwake(false) }
        rt.frame(at: 0.032)
        #expect(observed.value == [false, true, false])
        #expect(rt.takeWindowKeepAwake() == false)

        // Host seeding / WindowHandle path changes Cx without a window request.
        let seeded = rt.setKeepAwake(true)
        let repeated = rt.setKeepAwake(true)
        #expect(seeded)
        #expect(!repeated)
        #expect(rt.takeWindowKeepAwake() == nil)
        rt.frame(at: 0.048)
        #expect(observed.value == [false, true, false, true])

        // Push route delivers instead of queueing.
        let pushed = LockedBox<[Bool]>([])
        rt.onKeepAwakeRequest = { on in pushed.mutate { $0.append(on) } }
        rt.update { _, tx in tx.setKeepAwake(false) }
        #expect(pushed.value == [false])
        #expect(rt.takeWindowKeepAwake() == nil)
        #expect(!rt.keepAwake)
    }

    // MARK: WindowHandle (`keep_awake_window_handle_queues_events_and_tracks_state`)

    @Test func keepAwakeWindowHandleQueuesEventsAndTracksState() {
        let handle = WindowHandle(key: "kiosk")
        #expect(!handle.keepsAwake())

        handle.setKeepAwake(true)
        #expect(handle.keepsAwake())
        handle.setKeepAwake(false)
        #expect(!handle.keepsAwake())
        handle.setKeepAwake(true)
        #expect(handle.keepsAwake())

        #expect(handle.takeKeepAwakeHeadless() == [true, false, true])
        #expect(handle.takeKeepAwakeHeadless().isEmpty)

        // Seeding after an explicit handle call does not clobber the override.
        handle.seedKeepAwake(false)
        #expect(handle.keepsAwake())

        // Fresh handle seeded with true reports true immediately.
        let seeded = WindowHandle(key: "wall")
        seeded.seedKeepAwake(true)
        #expect(seeded.keepsAwake())
    }

    @Test func keepAwakeWindowHandleBindReplaysQueuedAndRoutesLive() {
        let handle = WindowHandle(key: "bind")
        handle.setKeepAwake(true)
        handle.setKeepAwake(false)
        let seen = LockedBox<[Bool]>([])
        handle.bindKeepAwake { on in seen.mutate { $0.append(on) } }
        #expect(seen.value == [true, false])
        handle.setKeepAwake(true)
        #expect(seen.value == [true, false, true])
        #expect(handle.takeKeepAwakeHeadless().isEmpty)

        handle.unbindKeepAwake()
        handle.setKeepAwake(false)
        #expect(seen.value.count == 3)
        #expect(handle.takeKeepAwakeHeadless() == [false])
    }

    // MARK: Controller (`IdleInhibit`) over an injected backend

    @Test func keepAwakeControllerAcquiresOnlyWhileShownAndRequested() {
        let backend = FakeBackend()
        let controller = KeepAwakeController(requested: false, reason: "Wall", backend: backend)
        controller.setRequested(true)
        #expect(backend.acquires == 0) // hidden: nothing acquired
        controller.setShown(true)
        #expect(backend.acquires == 1)
        #expect(backend.lastRequestReason == "Wall")
        #expect(controller.isInhibiting)
        #expect(controller.hasHold)

        controller.setRequested(true) // idempotent
        #expect(backend.acquires == 1)

        controller.setShown(false)
        #expect(backend.releases == 1)
        #expect(backend.live == 0)
        #expect(controller.requested)

        controller.setShown(true) // re-show re-acquires
        #expect(backend.acquires == 2)
        controller.setRequested(false)
        #expect(backend.releases == 2)
        #expect(!controller.hasHold)
    }

    @Test func keepAwakeControllerReleaseKeepsRequestAndUnavailableSurfaceHides() {
        let backend = FakeBackend()
        let controller = KeepAwakeController(requested: true, reason: "", backend: backend)
        controller.setShown(true)
        #expect(backend.live == 1)
        // Native window recreation: release then re-show.
        controller.release()
        #expect(backend.live == 0)
        #expect(controller.state == .hidden(requested: true))
        controller.setShown(true, surface: nil) // shown but no native window = hidden
        #expect(backend.live == 0)
        controller.setShown(true)
        #expect(backend.live == 1)
        #expect(backend.acquires == 2)
    }

    @Test func keepAwakeControllerDropReleasesHold() {
        let backend = FakeBackend()
        do {
            let controller = KeepAwakeController(requested: true, reason: "drop", backend: backend)
            controller.setShown(true)
            #expect(backend.live == 1)
        }
        #expect(backend.live == 0)
        #expect(backend.releases == 1)
    }

    @Test func keepAwakeControllerFailsSoftAndLogsOnce() {
        let backend = FakeBackend()
        backend.fail = true
        let controller = KeepAwakeController(requested: true, reason: "x", backend: backend)
        var logged: [String] = []
        controller.onFailure = { logged.append($0.message) }
        controller.setShown(true)
        #expect(controller.state == .shownIdle(requested: true))
        #expect(controller.lastFailure == KeepAwakeError("fake unavailable"))
        #expect(!controller.hasHold)
        controller.setRequested(true) // no retry spam
        controller.setShown(false)
        controller.setShown(true) // retries once, still fails, logs nothing new
        #expect(logged == ["fake unavailable"])
        #expect(controller.loggedFailure)

        backend.fail = false
        controller.setRequested(false)
        controller.setRequested(true)
        #expect(controller.isInhibiting)
        #expect(backend.live == 1)
    }

    @Test func keepAwakeSharedRefCountEngagesOnceAcrossWindows() {
        let log = LockedBox<[String]>([])
        let shared = KeepAwakeRefCount(
            engage: { log.mutate { $0.append("engage") }; return true },
            disengage: { log.mutate { $0.append("disengage") } }
        )
        struct Backend: KeepAwakeBackend {
            let shared: KeepAwakeRefCount
            func acquire(_ request: KeepAwakeRequest) -> Result<any KeepAwakeHold, KeepAwakeError> { shared.acquire() }
        }
        let a = KeepAwakeController(requested: true, reason: "a", backend: Backend(shared: shared))
        let b = KeepAwakeController(requested: true, reason: "b", backend: Backend(shared: shared))
        a.setShown(true)
        b.setShown(true)
        #expect(shared.count == 2)
        a.setShown(false)
        #expect(log.value == ["engage"])
        b.setRequested(false)
        #expect(log.value == ["engage", "disengage"])
        #expect(shared.refCountState == .idle)
    }

    @Test func keepAwakeWindowGlueRoundTrip() {
        let backend = FakeBackend()
        let handle = WindowHandle(key: "glue")
        let window = KeepAwakeWindow(handle: handle, requested: true, reason: "Glue", backend: backend)
        #expect(handle.keepsAwake())
        #expect(window.controller.requested)
        window.sync(shown: true)
        #expect(backend.live == 1)

        var runtime = KeepAwakeRuntimeState(requested: true)
        var tx = Tx()
        tx.setKeepAwake(false)
        runtime.latch(tx)
        window.apply(runtime.takeWindowRequest())
        #expect(!handle.keepsAwake())
        #expect(backend.live == 0)

        var changed = false
        window.set(true, runtime: { changed = runtime.setRequested($0); return changed })
        #expect(changed)
        #expect(handle.keepsAwake())
        #expect(backend.live == 1)

        window.close()
        #expect(backend.live == 0)
        #expect(window.controller.requested)
    }

    @Test func keepAwakeBackendRegistrationSeam() {
        #expect(KeepAwakeRequest(reason: "r").appId == "rune")
        // The built-in backend type is platform specific; never acquire it here.
        #if os(macOS) && canImport(IOKit)
        #expect(KeepAwake.builtInBackend is MacKeepAwakeBackend)
        #expect(MacKeepAwakeHold.assertionType == "PreventUserIdleDisplaySleep")
        #endif
        let noop = NoopKeepAwakeBackend()
        let hold = try? noop.acquire(KeepAwakeRequest(reason: "")).get()
        #expect(hold is NoopKeepAwakeHold)
    }

    // MARK: Wayland (`idle_inhibit/wayland.rs`) over the existing WaylandIdleInhibit machine

    @Test func keepAwakeWaylandHoldCreatesFlushesAndDestroysOnce() throws {
        let log = LockedBox<[String]>([])
        let token = UnsafeMutableRawPointer(bitPattern: 0x1000)!
        let surface = KeepAwakeWaylandSurface(
            hasManager: { true },
            create: { log.mutate { $0.append("create") }; return token },
            destroy: { ptr in log.mutate { $0.append(ptr == token ? "destroy" : "destroy?") } },
            flush: { log.mutate { $0.append("flush") } }
        )
        let hold = try WaylandKeepAwakeHold.acquire(surface).get()
        #expect(hold.isActive)
        #expect(log.value == ["create", "flush"])
        hold.release()
        hold.release()
        #expect(!hold.isActive)
        #expect(log.value == ["create", "flush", "destroy", "flush"])
    }

    @Test func keepAwakeWaylandHoldFailsSoftWithoutManager() {
        let surface = KeepAwakeWaylandSurface(
            hasManager: { false }, create: { nil }, destroy: { _ in }, flush: {}
        )
        guard case .failure(let error) = WaylandKeepAwakeHold.acquire(surface) else {
            Issue.record("expected failure")
            return
        }
        #expect(error.message.contains("zwp_idle_inhibit_manager_v1"))
    }

    // MARK: X11 D-Bus (`idle_inhibit/x11.rs`)

    @Test func keepAwakeX11SharedInhibitorRefcountsAndUninhibitsWithCookie() throws {
        let log = LockedBox<[String]>([])
        let inhibitor = X11ScreenSaverInhibitor(transport: .init(
            inhibit: { app, reason in log.mutate { $0.append("inhibit \(app) \(reason)") }; return 42 },
            uninhibit: { cookie in log.mutate { $0.append("uninhibit \(cookie)") } }
        ))
        var a: (any KeepAwakeHold)? = try inhibitor.acquire(app: "", reason: "").get()
        let b = try inhibitor.acquire(app: "other", reason: "other").get()
        inhibitor.waitUntilIdle()
        #expect(inhibitor.count == 2)
        #expect(inhibitor.cookie == 42)
        #expect(log.value == ["inhibit rune Keeping display awake"])
        a = nil
        _ = a
        inhibitor.waitUntilIdle()
        #expect(log.value.count == 1)
        b.release()
        inhibitor.waitUntilIdle()
        #expect(log.value == ["inhibit rune Keeping display awake", "uninhibit 42"])
        #expect(inhibitor.cookie == nil)
    }

    @Test func keepAwakeX11ServiceUnavailableFailsSoft() throws {
        let inhibitor = X11ScreenSaverInhibitor(transport: .init(inhibit: { _, _ in nil }, uninhibit: { _ in }))
        let hold = try inhibitor.acquire(app: "rune", reason: "r").get()
        inhibitor.waitUntilIdle()
        #expect(inhibitor.cookie == nil)
        hold.release()
        inhibitor.waitUntilIdle()
        #expect(inhibitor.count == 0)
    }

    #if os(macOS)
    @Test func keepAwakeScreenSaverDBusFailsSoftWithoutLibdbus() {
        let bus = ScreenSaverDBus()
        #expect(bus.inhibit(app: "rune", reason: "test") == nil)
        bus.uninhibit(1)
    }
    #endif
}

/// Minimal lock-protected box for `@Sendable` test closures.
private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T { lock.withLock { stored } }
    func mutate(_ body: (inout T) -> Void) { lock.withLock { body(&stored) } }
}
