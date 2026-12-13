import Foundation
import Testing
@testable import Rune

// Port of upstream `crates/rune/src/platform/ios/lifecycle_tests.rs` (anomalyco/rune) against
// `Sources/Rune/IOS/IOSLifecycle.swift` (`IOSViewGate`, `IOSEventPump`, `IOSLifecycle`) and
// `Sources/Rune/IOS/IOSMachine.swift` (`IOSHostMachine`, `IOSHostState`, `IOSHostEvent`,
// `IOSHostEffect`).

private typealias Event = IOSHostEvent
private typealias Effect = IOSHostEffect

/// Minimal host-side harness mirroring `RuneIOSView`'s view cell + strong retain hold +
/// `IOSEventPump` + `IOSViewGate`, so every lifetime hazard in #3327 is exercised without UIKit.
private final class MockView {
    typealias EffectCallback = (Effect, MockView) -> Void

    let gate = IOSViewGate()
    let pump = IOSEventPump<Event>()
    var state = IOSHostState()
    var effectsLog: [Effect] = []
    var onEffect: EffectCallback?
    var deallocated = false
    /// Stands in for Rust's `RefCell` borrow of `inner` held across effect callbacks: a reentrant
    /// `runEvent` while it is set means `IOSEventPump` failed to defer a nested dispatch.
    private var borrowed = false

    func setOnEffect(_ cb: @escaping EffectCallback) { onEffect = cb }

    static func step(_ view: MockView, _ event: Event) {
        // Hold a strong reference across the entire dispatch, mirroring `Retained::retain`.
        let keepAlive = view
        withExtendedLifetime(keepAlive) {
            if event == .destroy { keepAlive.gate.markDestroying() }
            keepAlive.pump.dispatch(event) { next in
                runEvent(keepAlive, next)
            }
        }
    }

    static func runEvent(_ view: MockView, _ initial: Event) {
        #expect(!view.borrowed, "EventPump must serialize reentrant dispatches before borrowing inner")
        var queue = [initial]
        var idx = 0
        while idx < queue.count {
            let ev = queue[idx]
            idx += 1
            if ev == .destroy { view.gate.markDestroying() }
            let effects = IOSHostMachine.step(&view.state, ev)
            let cb = view.onEffect
            view.onEffect = nil
            for effect in effects {
                var isDraw = false
                if case .drawFrame = effect { isDraw = true }
                view.effectsLog.append(effect)
                if let cb {
                    // Hold an active "borrow" during the callback just like `run_event` in `view.rs`.
                    view.borrowed = true
                    cb(effect, view)
                    view.borrowed = false
                }
                if isDraw {
                    queue.append(.frameDone(animating: false, wakeAfterSecs: nil))
                }
            }
            view.onEffect = cb
        }
    }

    func dealloc() {
        gate.markDeallocating()
        pump.dispatch(.destroy) { ev in
            effectsLog.append(contentsOf: IOSHostMachine.step(&state, ev))
        }
        deallocated = true
    }

    static func attachDefault(_ view: MockView) {
        step(view, .windowAttached(
            viewport: SIMD2(390, 844), scale: 3.0, dark: true, safeArea: SIMD4(47, 0, 34, 0)
        ))
    }
}

private final class Flag { var value = false }

@Suite struct Sync3355MobileIOSHostLifecycleTests {
    @Test func viewGateTransitionsAreStrictlyMonotonic() {
        let gate = IOSViewGate()
        #expect(gate.isWakeAlive)
        #expect(gate.canRetain)

        gate.markDestroying()
        #expect(!gate.isWakeAlive)
        #expect(gate.canRetain, "destroying view is not in dealloc yet")

        gate.markDeallocating()
        #expect(!gate.isWakeAlive)
        #expect(!gate.canRetain, "deallocating view must never be retained")

        // Calling markDestroying after markDeallocating must never re-enable retain.
        gate.markDestroying()
        #expect(!gate.isWakeAlive)
        #expect(!gate.canRetain)
    }

    @Test func queuedCrossThreadWakesDropSafelyAfterDestroyOrDealloc() async {
        let gate = IOSViewGate()

        // Simulate background threads capturing the gate (like `dispatch_wake`) and queuing jobs
        // that will run on the main queue only after the view is destroyed/deallocated.
        let queued: [(IOSViewGate, Bool)] = await withTaskGroup(of: (IOSViewGate, Bool).self) { group in
            for _ in 0..<4 {
                group.addTask { (gate, gate.isWakeAlive) }
            }
            var out: [(IOSViewGate, Bool)] = []
            for await job in group { out.append(job) }
            return out
        }
        #expect(queued.count == 4)
        for (_, aliveWhenQueued) in queued { #expect(aliveWhenQueued) }

        // Main thread destroys and deallocates the view before any queued main-queue wake runs.
        gate.markDestroying()
        gate.markDeallocating()

        var delivered = 0
        for (slot, _) in queued where slot.isWakeAlive {
            delivered += 1
        }
        #expect(delivered == 0, "queued wakes must be dropped after teardown")
    }

    @Test func reentrantDestroyInsideFrameIsDeferredAndCompletesTeardown() {
        let view = MockView()
        MockView.attachDefault(view)

        // Simulate `onReady` calling `rune_ios_view_destroy` while Swift still owns the view.
        let fired = Flag()
        view.setOnEffect { effect, v in
            guard case .drawFrame = effect, !fired.value else { return }
            fired.value = true
            MockView.step(v, .destroy)
            // Wake gate must already be closed immediately when Destroy is deferred.
            #expect(!v.gate.isWakeAlive)
            // Subsequent events after Destroy is queued must be dropped cleanly.
            MockView.step(v, .wake)
        }

        MockView.step(view, .displayLinkTick(targetTimestamp: nil))

        #expect(view.state.destroyed, "deferred Destroy must run once frame ends")
        #expect(view.state.surface == .detached)
        #expect(view.state.link == .stopped)
        #expect(view.effectsLog.contains(.detachSurface))
        #expect(view.effectsLog.contains(.shutdown))

        // Later dealloc must not duplicate Shutdown.
        let shutdownsBefore = view.effectsLog.filter { $0 == .shutdown }.count
        view.dealloc()
        let shutdownsAfter = view.effectsLog.filter { $0 == .shutdown }.count
        #expect(shutdownsBefore == 1)
        #expect(shutdownsAfter == 1)
    }

    @Test func reentrantWindowDetachInsideFrameIsNotLost() {
        let view = MockView()
        MockView.attachDefault(view)

        let fired = Flag()
        view.setOnEffect { effect, v in
            guard case .drawFrame = effect, !fired.value else { return }
            fired.value = true
            // Simulate removing view from superview during onReady -> synchronous didMoveToWindow(nil).
            MockView.step(v, .windowDetached)
        }

        MockView.step(view, .displayLinkTick(targetTimestamp: nil))

        #expect(!view.state.windowAttached)
        #expect(view.state.surface == .detached)
        #expect(view.state.link == .stopped)
        #expect(view.effectsLog.contains(.detachSurface))
    }

    @Test func reentrantLayoutChangeDuringIdleFrameIsNotSwallowedByFrameDone() {
        let view = MockView()
        MockView.attachDefault(view)

        let fired = Flag()
        view.setOnEffect { effect, v in
            guard case .drawFrame = effect, !fired.value else { return }
            fired.value = true
            MockView.step(v, .layoutChanged(viewport: SIMD2(844, 390), scale: 3.0))
        }

        MockView.step(view, .displayLinkTick(targetTimestamp: nil))

        #expect(view.state.surface == .attached(viewport: SIMD2(844, 390), scale: 3.0))
        #expect(
            view.state.link == .running,
            "deferred resize must restart display link after FrameDone(animating: false)"
        )
    }

    @Test func destroyClosesWakeGateBeforeTouchCancelAndDetachCallbacks() {
        let view = MockView()
        MockView.attachDefault(view)
        MockView.step(view, .touch(id: 1, rawPhase: IOSTouch.phaseBegan, x: 10.0, y: 20.0, timeSecs: 1.0))

        let sawAliveDuringTeardown = Flag()
        let sawDetach = Flag()

        view.setOnEffect { effect, v in
            let isDetach = effect == .detachSurface
            var isTeardownEffect = isDetach || effect == .shutdown
            if case .touch = effect { isTeardownEffect = true }
            guard isTeardownEffect else { return }
            if v.gate.isWakeAlive {
                sawAliveDuringTeardown.value = true
            }
            if isDetach {
                sawDetach.value = true
                // Simulate a detach callback posting a lifecycle notification / wake.
                if v.gate.isWakeAlive {
                    MockView.step(v, .backgrounded)
                }
                // Even a direct reentrant step during teardown must be ignored cleanly.
                MockView.step(v, .foregrounded)
            }
        }

        MockView.step(view, .destroy)

        #expect(sawDetach.value, "DetachSurface must have run during Destroy")
        #expect(
            !sawAliveDuringTeardown.value,
            "WakeSlot/ViewGate must be cleared BEFORE Touch(Cancelled) and DetachSurface callbacks run"
        )
        #expect(view.state.destroyed)
    }

    @Test func strongHoldKeepsViewAliveAcrossMultiStepLayoutCallbackWhenOwnerDrops() {
        final class Owner { var view: MockView? }
        let owner = Owner()
        owner.view = MockView()
        weak let weakView = owner.view

        owner.view?.setOnEffect { effect, _ in
            if case .attachSurface = effect {
                // Drop the last external owner during the first step (like `onWindow` removing view).
                owner.view = nil
            }
        }

        // Simulate `layoutSubviews`: retain strongly at entry across BOTH steps!
        do {
            let keepAlive = owner.view!
            withExtendedLifetime(keepAlive) {
                MockView.step(keepAlive, .windowAttached(
                    viewport: SIMD2(390, 844), scale: 3.0, dark: true, safeArea: .zero
                ))
                // External owner is already gone, yet `keepAlive` still keeps the view live for step 2!
                #expect(owner.view == nil)
                #expect(weakView != nil)
                MockView.step(keepAlive, .safeAreaChanged(SIMD4(59, 0, 34, 0)))
                #expect(keepAlive.state.safeArea == SIMD4(59, 0, 34, 0))
                // Only now, after all borrows end, `keepAlive` drops (triggering dealloc in UIKit).
            }
        }
        #expect(weakView == nil)
    }

    @Test func nestedReentrantDetachThenDestroyDrainsInFifoOrder() {
        let pump = IOSEventPump<Event>()
        var order: [Event] = []

        pump.dispatch(.displayLinkTick(targetTimestamp: nil)) { ev in
            let isTick = ev == .displayLinkTick(targetTimestamp: nil)
            let isDetach = ev == .windowDetached
            order.append(ev)
            if isTick {
                pump.dispatch(.windowDetached) { _ in Issue.record("unreachable") }
            } else if isDetach {
                pump.dispatch(.destroy) { _ in Issue.record("unreachable") }
                // Must be ignored once Destroy is queued.
                pump.dispatch(.foregrounded) { _ in Issue.record("unreachable") }
            }
        }

        #expect(order == [.displayLinkTick(targetTimestamp: nil), .windowDetached, .destroy])
    }

    // `panic_during_active_dispatch_unwinds_guard_so_dealloc_destroy_still_runs`: n/a in Swift.
    // It uses `catch_unwind` to verify `EventPump`'s `ActiveGuard` clears on panic; Swift traps
    // instead of unwinding, so there is no recoverable panic path to test (`IOSEventPump.dispatch`
    // still clears leftovers in its `defer`).

    @Test func mapsEveryUiContentSizeCategorySymbolicAndRawValueMonotonically() {
        // Every UIContentSizeCategory size from Apple's HIG (body pt size relative to 17 pt Large).
        let ordered: [(String, String, Double)] = [
            ("UIContentSizeCategoryExtraSmall", "UICTContentSizeCategoryXS", 14.0 / 17.0),
            ("UIContentSizeCategorySmall", "UICTContentSizeCategoryS", 15.0 / 17.0),
            ("UIContentSizeCategoryMedium", "UICTContentSizeCategoryM", 16.0 / 17.0),
            ("UIContentSizeCategoryLarge", "UICTContentSizeCategoryL", 17.0 / 17.0),
            ("UIContentSizeCategoryExtraLarge", "UICTContentSizeCategoryXL", 19.0 / 17.0),
            ("UIContentSizeCategoryExtraExtraLarge", "UICTContentSizeCategoryXXL", 21.0 / 17.0),
            ("UIContentSizeCategoryExtraExtraExtraLarge", "UICTContentSizeCategoryXXXL", 23.0 / 17.0),
            ("UIContentSizeCategoryAccessibilityMedium", "UICTContentSizeCategoryAccessibilityM", 28.0 / 17.0),
            ("UIContentSizeCategoryAccessibilityLarge", "UICTContentSizeCategoryAccessibilityL", 33.0 / 17.0),
            ("UIContentSizeCategoryAccessibilityExtraLarge", "UICTContentSizeCategoryAccessibilityXL", 40.0 / 17.0),
            ("UIContentSizeCategoryAccessibilityExtraExtraLarge", "UICTContentSizeCategoryAccessibilityXXL", 47.0 / 17.0),
            ("UIContentSizeCategoryAccessibilityExtraExtraExtraLarge", "UICTContentSizeCategoryAccessibilityXXXL", 53.0 / 17.0),
        ]

        #expect(ordered.count == 12)
        var prev: Float = 0.0
        for (symbolic, raw, expected) in ordered {
            guard let symScale = IOSLifecycle.contentSizeCategoryToTextScale(symbolic) else {
                Issue.record("missing mapping for \(symbolic)")
                continue
            }
            guard let rawScale = IOSLifecycle.contentSizeCategoryToTextScale(raw) else {
                Issue.record("missing mapping for \(raw)")
                continue
            }
            #expect(symScale.bitPattern == rawScale.bitPattern, "\(symbolic) vs \(raw)")
            #expect(abs(symScale - Float(expected)) < 1e-6, "\(symbolic): got \(symScale), expected \(expected)")
            #expect(symScale > prev, "\(symbolic) (\(symScale)) must exceed previous (\(prev))")
            prev = symScale
        }

        #expect(IOSLifecycle.contentSizeCategoryToTextScale("UIContentSizeCategoryLarge") == IOSLifecycle.defaultTextScale)
        #expect(IOSLifecycle.contentSizeCategoryToTextScale("UICTContentSizeCategoryL") == IOSLifecycle.defaultTextScale)

        #expect(IOSLifecycle.contentSizeCategoryToTextScale("UIContentSizeCategoryUnspecified") == nil)
        #expect(IOSLifecycle.contentSizeCategoryToTextScale("UICTContentSizeCategoryUnspecified") == nil)
        #expect(IOSLifecycle.contentSizeCategoryToTextScale("") == nil)
        #expect(IOSLifecycle.contentSizeCategoryToTextScale("UnknownCategory") == nil)
    }

    @Test func sanitizesDynamicTypeTextScaleBoundsAndInvalidValues() {
        let sanitize = IOSLifecycle.sanitizeTextScale
        let defaultScale = IOSLifecycle.defaultTextScale

        #expect(sanitize(1.0) == 1.0)
        #expect(sanitize(2.35) == 2.35)
        #expect(sanitize(0.05) == PlatformTextScale.minScale)
        #expect(sanitize(20.0) == PlatformTextScale.maxScale)
        #expect(sanitize(0.0) == defaultScale)
        #expect(sanitize(-1.0) == defaultScale)
        #expect(sanitize(.nan) == defaultScale)
        #expect(sanitize(.infinity) == defaultScale)
    }

    @Test func decodesAllObservedUikitLifecycleNotifications() {
        #expect(IOSLifecycle.observedNotifications.count == 19)
        #expect(Set(IOSLifecycle.observedNotifications.map(\.name)).count == 19)
        #expect(Set(IOSLifecycle.observedNotifications.map(\.kind)) == Set(IOSLifecycleNotification.allCases))
        #expect(IOSLifecycle.notification(fromName: IOSLifecycle.willResignActive) == .willResignActive)
        #expect(IOSLifecycle.notification(fromName: IOSLifecycle.didBecomeActive) == .didBecomeActive)
        #expect(IOSLifecycle.notification(fromName: IOSLifecycle.didEnterBackground) == .didEnterBackground)
        #expect(IOSLifecycle.notification(fromName: IOSLifecycle.willEnterForeground) == .willEnterForeground)
        #expect(IOSLifecycle.notification(fromName: IOSLifecycle.willTerminate) == .willTerminate)
        #expect(IOSLifecycle.notification(fromName: IOSLifecycle.didReceiveMemoryWarning) == .didReceiveMemoryWarning)
        #expect(IOSLifecycle.notification(fromName: IOSLifecycle.reduceMotionChanged) == .reduceMotionChanged)
        #expect(IOSLifecycle.notification(fromName: IOSLifecycle.increasedContrastChanged) == .increasedContrastChanged)
        #expect(IOSLifecycle.notification(fromName: IOSLifecycle.reducedTransparencyChanged) == .reducedTransparencyChanged)
        #expect(IOSLifecycle.notification(fromName: IOSLifecycle.contentSizeCategoryChanged) == .contentSizeCategoryChanged)
        #expect(IOSLifecycle.notification(fromName: "UIDeviceOrientationDidChangeNotification") == nil)
    }

    @Test func reduceMotionAndDynamicTypePropagateIntoCxAndInvalidateMemos() throws {
        final class Probe {
            var reduced = false
            var scale: Float = 0.0
            var memoBuilds = 0
        }
        struct ProbeState { let probe: Probe }

        let probe = Probe()
        let rt = Runtime<ProbeState>(
            state: ProbeState(probe: probe),
            viewport: Vec2(390, 844),
            pixelScale: 3.0,
            systemDark: true
        ) { s, cx in
            let rm = cx.systemReducedMotion()
            let ts = cx.systemTextScale()
            s.probe.reduced = rm
            s.probe.scale = ts
            let p = s.probe
            return el().size(390, 844).children([
                memo("ios-prefs", 0 as UInt8) {
                    p.memoBuilds += 1
                    return text("\(rm):\(String(format: "%.2f", ts))")
                },
            ])
        }

        _ = rt.frame(at: 0.0)
        #expect(!probe.reduced)
        #expect(probe.scale == 1.0)
        #expect(probe.memoBuilds == 1)

        rt.setSystemReducedMotion(true)
        _ = rt.frame(at: 0.0)
        #expect(probe.reduced)
        #expect(probe.memoBuilds == 2)

        let axLarge = try #require(
            IOSLifecycle.contentSizeCategoryToTextScale("UIContentSizeCategoryAccessibilityLarge"),
            "AccessibilityLarge mapped"
        )
        rt.setSystemTextScale(axLarge)
        _ = rt.frame(at: 0.0)
        #expect(abs(probe.scale - (33.0 / 17.0)) < 1e-6)
        #expect(probe.memoBuilds == 3)
    }

    @Test("App.onMemoryWarning builder registers the hook (app_on_memory_warning_builder_registers_hook)")
    @MainActor
    func appOnMemoryWarningBuilderRegistersHook() {
        let app = App(title: "Mem", size: Vec2(390, 844), state: UInt32(0)) { _, _ in el() }
            .onMemoryWarning { count, _ in
                count += 1
                return false
            }
        #expect(app.onMemoryWarningHook != nil)
    }
}
