import Foundation
import Testing
import RuneMotion
@testable import Rune

/// `crates/rune/src/runtime/scroll/trackpad_tests.rs` + the `x_tests.rs` changes of upstream
/// 93b148549 "Linux/BSD trackpad momentum coasting + elastic edge bounce": phased precise
/// trackpad deltas on a runtime with synthesized trackpad momentum rubber-band past the ends,
/// coast on lift, stop dead after resting fingers or under reduced motion, and give way to any
/// new input.
@Suite("Sync3355 runtime scroll trackpad momentum (scroll/trackpad.rs, 93b148549)")
@MainActor
struct Sync3355RuntimeScrollTrackpadTests {
    typealias TM = TrackpadMomentum
    nonisolated static let dt: Double = 1.0 / 60.0

    /// Collects each `onScrollOffset` report's source.
    final class SourceLog: @unchecked Sendable {
        var sources: [ScrollSource] = []
    }

    /// `Runtime::new(s, view, size, Env::new(true, 1.0))`, `set_trackpad_momentum(true)`,
    /// `frame(0.0)`, `pointer_move(…)`, with the runtime's clock kept by the test (`frame(dt)`
    /// upstream advances it by `dt`).
    final class App<S> {
        let rt: Runtime<S>
        var now: Double = 0
        let x: Float
        let y: Float

        init(_ s: S, size: Vec2 = Vec2(300, 300), momentum: Bool = true, pointer: Vec2 = Vec2(150, 150),
             view: @escaping (S, inout Cx<S>) -> El<S>) {
            rt = Runtime(state: s, viewport: size, pixelScale: 1.0, systemDark: true, view: view)
            x = pointer.x
            y = pointer.y
            rt.setTrackpadMomentum(momentum)
            _ = rt.frame(at: 0)
            rt.pointerMove(to: pointer, at: 0)
        }

        /// `rt.frame(dt)`: whether anything still moves.
        @discardableResult
        func frame(_ dt: Double = Sync3355RuntimeScrollTrackpadTests.dt) -> Bool {
            now += dt
            _ = rt.frame(at: now)
            return rt.isAnimating
        }

        /// `settle(rt, max_frames)`: frames until nothing moves, returning how many ran.
        @discardableResult
        func settle(_ maxFrames: Int, sourceLocation: SourceLocation = #_sourceLocation) -> Int {
            for i in 1...maxFrames where !frame() { return i }
            Issue.record("scroll never settled within \(maxFrames) frames", sourceLocation: sourceLocation)
            return maxFrames
        }

        /// `WheelEvent::new(dx, dy).at(x, y).phase(phase).precise(true)`.
        func pad(_ dx: Float, _ dy: Float, _ phase: GesturePhase, x: Float? = nil, y: Float? = nil) {
            rt.wheelEvent(WheelEvent(dx: dx, dy: dy, precise: true, phase: phase, x: x ?? self.x, y: y ?? self.y), now: now)
        }

        /// `wheel_core(rt.core_mut(), WheelInput { … })`: a host wheel delivered at the pointer.
        func wheelCore(_ w: LayerShellPointer.WheelInput) {
            rt.wheelEvent(WheelEvent(dx: w.dx, dy: w.dy, precise: w.precise, notch: w.notch, phase: w.phase, mods: w.mods, x: x, y: y), now: now)
        }

        /// A whole Linux mouse-wheel notch down (`WheelInput { dy: -120, notch: true, … }`).
        func notchDown() {
            wheelCore(LayerShellPointer.WheelInput(dx: 0, dy: -120, ticks: -1, phase: .changed, precise: false, notch: true))
        }

        func path(_ key: String) -> String {
            guard let n = rt.flatNodes.first(where: { $0.key == key }) else { fatalError("missing scroll node \(key)") }
            return n.path
        }

        /// `scroll_offset(rt, key)`: (vertical, horizontal).
        func offset(_ key: String) -> (Double, Double) {
            let o = rt.scrollOffset(forKey: key)
            return (Double(o.y), Double(o.x))
        }

        /// `scroll_max(rt, key)`: (vertical, horizontal).
        func max(_ key: String) -> (Double, Double) {
            let m = rt.scrollMaxExtents[path(key)] ?? .zero
            return (Double(m.y), Double(m.x))
        }

        /// `scroll_pinned(rt, key)`: the Swift runtime's stick-to-bottom follow set.
        func pinned(_ key: String) -> Bool {
            rt.wasPinnedToBottom.contains(path(key))
        }

        func scrollTo(_ key: String, y: Float) {
            rt.update(at: now) { _, tx in tx.scrollToInstant(key, x: 0, y: y) }
        }
    }

    nonisolated static func listView(_ s: Void, _ cx: inout Cx<Void>) -> El<Void> {
        col().size(300, 300).child(
            col().key("list").size(300, 300)
                .scroll(ScrollSpec(stickBottom: false))
                .child(el().wFull().h(3000))
        )
    }

    /// `trackpad_rt()`.
    static func trackpadApp() -> App<Void> { App((), view: listView) }

    static func run(_ state: inout TM.State, _ event: TM.Event) -> [TM.Effect] {
        Array(TM.step(&state, event))
    }

    // MARK: - Pure state machine

    @Test("trackpad_tests.rs state_machine_velocity_over_window_and_hold_timeout")
    func stateMachineVelocityOverWindowAndHoldTimeout() {
        let id = NodeId(7)
        var state = TM.State.idle
        #expect(Self.run(&state, .began(now: 0)) == [.catch])
        #expect(Self.run(&state, .delta(id: id, horizontal: false, delta: -40, now: 0))
            == [.startPan(id: id, horizontal: false), .pan(id: id, horizontal: false, travel: -40)])
        for i in 1...3 {
            let t = Double(i) * 0.016
            #expect(Self.run(&state, .delta(id: id, horizontal: false, delta: -40, now: t))
                == [.pan(id: id, horizontal: false, travel: -40 * Float(i + 1))])
        }
        // Lift 16 ms after last move: speed is (-160 - -40) / 0.048 = -2500 pt/s.
        let end = Self.run(&state, .ended(now: 0.064))
        #expect(state == .idle)
        guard case .end(let eid, false, let velocity)? = end.first, end.count == 1 else {
            Issue.record("unexpected end effects: \(end)")
            return
        }
        #expect(eid == id)
        #expect(abs(velocity + 2500) < 1, "expected ~-2500 pt/s, got \(velocity)")

        // Resting >= 100 ms before lift produces zero velocity.
        _ = Self.run(&state, .began(now: 1.0))
        _ = Self.run(&state, .delta(id: id, horizontal: false, delta: -40, now: 1.0))
        _ = Self.run(&state, .delta(id: id, horizontal: false, delta: -40, now: 1.016))
        #expect(Self.run(&state, .ended(now: 1.120)) == [.end(id: id, horizontal: false, velocity: 0)])
    }

    @Test("trackpad_tests.rs state_machine_direction_reversal_slow_nudge_and_zero_dt_safety")
    func stateMachineDirectionReversalSlowNudgeAndZeroDtSafety() {
        let id = NodeId(3)
        var state = TM.State.idle
        // Reversing direction mid-swipe flings in the final direction.
        _ = Self.run(&state, .began(now: 0))
        _ = Self.run(&state, .delta(id: id, horizontal: false, delta: -40, now: 0))
        _ = Self.run(&state, .delta(id: id, horizontal: false, delta: -40, now: 0.016))
        _ = Self.run(&state, .delta(id: id, horizontal: false, delta: 20, now: 0.032))
        _ = Self.run(&state, .delta(id: id, horizontal: false, delta: 20, now: 0.048))
        let reversed = Self.run(&state, .ended(now: 0.056))
        if case .end(_, _, let velocity)? = reversed.first, reversed.count == 1 {
            #expect(velocity > 1000, "expected positive reversed velocity, got \(velocity)")
        } else {
            Issue.record("unexpected effects: \(reversed)")
        }

        // Same-timestamp events (dt == 0) never divide by zero or produce NaN.
        _ = Self.run(&state, .began(now: 2.0))
        _ = Self.run(&state, .delta(id: id, horizontal: false, delta: -50, now: 2.0))
        #expect(Self.run(&state, .ended(now: 2.0)) == [.end(id: id, horizontal: false, velocity: 0)])

        // Slow positioning below MIN_COAST_VELOCITY releases with 0 velocity.
        _ = Self.run(&state, .began(now: 3.0))
        _ = Self.run(&state, .delta(id: id, horizontal: false, delta: -0.3, now: 3.0))
        _ = Self.run(&state, .delta(id: id, horizontal: false, delta: -0.3, now: 3.016))
        #expect(Self.run(&state, .ended(now: 3.020)) == [.end(id: id, horizontal: false, velocity: 0)])
    }

    @Test("trackpad_tests.rs state_machine_catch_release_and_lost_transitions")
    func stateMachineCatchReleaseAndLostTransitions() {
        let id = NodeId(9)
        var state = TM.State.idle
        #expect(Self.run(&state, .began(now: 0)) == [.catch])
        #expect(Self.run(&state, .ended(now: 0.01)) == [.releaseCatch])
        #expect(state == .idle)

        _ = Self.run(&state, .began(now: 1.0))
        _ = Self.run(&state, .delta(id: id, horizontal: true, delta: 24, now: 1.0))
        #expect(Self.run(&state, .lost) == [.end(id: id, horizontal: true, velocity: 0)])
        #expect(state == .idle)
    }

    @Test("trackpad_tests.rs inv_rubber_band_round_trips_top_bottom_and_clamps_extremes")
    func invRubberBandRoundTripsTopBottomAndClampsExtremes() {
        let forward = { (to: Double, max: Double) -> Double in
            let edge = Swift.min(Swift.max(to, 0), max)
            let over = to - edge
            return edge + over * TM.rubberCoeff / (1.0 + abs(over) * TM.rubberCoeff / TM.rubberDim)
        }
        for (to, max) in [(-144.0, 500.0), (-20.0, 500.0), (0.0, 500.0), (250.0, 500.0), (644.0, 500.0)] {
            let pulled = forward(to, max)
            let back = TM.invRubberBand(pulled, max: max)
            #expect(abs(back - to) < 1e-6, "round trip mismatch for to=\(to): pulled=\(pulled), back=\(back)")
        }
        // Extreme out-of-range offsets remain finite.
        #expect(TM.invRubberBand(-1000, max: 500).isFinite)
        #expect(TM.invRubberBand(2000, max: 500).isFinite)
    }

    // MARK: - x_tests.rs (`WheelLock::began` `os_momentum`)

    @Test("x_tests.rs an_ended_gestures_momentum_has_the_gap_its_end_time_measures (os_momentum) + synthesized hosts start fresh")
    func beganOsMomentumGatesTheMomentumGap() {
        var lock = WheelLock()
        lock.began(at: 0.5, active: true, queued: false, pending: nil, osMomentum: true)
        lock.setOwner(lock.gesture, .vertical)
        lock.ended(at: 1.0)
        let gesture = lock.gesture
        let soon = 1.0 + WheelLock.momentumGap * 0.5
        lock.began(at: soon, active: true, queued: false, pending: nil, osMomentum: true)
        #expect(lock.phase == .momentum(at: soon), "within the gap: its momentum")
        #expect(lock.gesture == gesture, "keeping the gesture")

        // A host that synthesizes its own momentum never sends OS momentum: every `began` is new.
        var synth = WheelLock()
        synth.began(at: 0.5, active: true, queued: false, pending: nil, osMomentum: false)
        synth.setOwner(synth.gesture, .vertical)
        synth.ended(at: 1.0)
        let first = synth.gesture
        synth.began(at: soon, active: true, queued: false, pending: nil, osMomentum: false)
        #expect(synth.phase == .phased(at: soon))
        #expect(!synth.momentum)
        #expect(synth.gesture != first, "a fresh gesture")
    }

    @Test("x.rs WheelLock.delta reports a phased gesture cut short without its end")
    func deltaReportsAStalePhasedGesture() {
        var lock = WheelLock()
        lock.began(at: 0, active: false, queued: false, pending: nil)
        let live = lock.delta(at: 0.01, dx: 0, dy: -10, pending: nil)
        #expect(!live)
        let stale = lock.delta(at: 0.01 + WheelLock.phasedIdle + 0.01, dx: 0, dy: -10, pending: nil)
        #expect(stale, "idle past PHASED_IDLE: lost")
        lock.ended(at: 3.0)
        let afterEnd = lock.delta(at: 3.01, dx: 0, dy: -10, pending: nil)
        #expect(!afterEnd, "an ended gesture is not lost")
    }

    @Test("api.rs trackpad_momentum defaults off; NATIVE_DEFAULT only on Linux/BSD")
    func trackpadMomentumDefaults() {
        let rt = Runtime(state: (), viewport: Vec2(300, 300), pixelScale: 1.0, systemDark: true, view: Self.listView)
        #expect(rt.trackpadMomentum == false)
        rt.setTrackpadMomentum(true)
        #expect(rt.trackpadMomentum)
        #if os(Linux) || os(FreeBSD) || os(OpenBSD)
        #expect(TM.nativeDefault)
        #else
        #expect(!TM.nativeDefault)
        #endif
    }

    // MARK: - Runtime integration

    @Test("trackpad_tests.rs linux_discrete_wheel_notches_glide_and_respect_reduced_motion")
    func linuxDiscreteWheelNotchesGlideAndRespectReducedMotion() {
        let app = Self.trackpadApp()
        // Regular Linux window: a whole notch -> 120 pt via the wheel curve. (`line_delta_is_notch`
        // on non-Apple unix is host side, `input/host_events/wheel.rs`.)
        app.notchDown()
        #expect(app.frame(), "first frame after notch starts glide")
        var mid = app.offset("list").0
        if mid == 0 {
            #expect(app.frame(), "second frame steps mid-glide")
            mid = app.offset("list").0
        }
        #expect(mid > 0 && mid < 120, "notch must glide instead of jumping in one frame: \(mid)")
        app.settle(30)
        #expect(abs(app.offset("list").0 - 120) < 1e-3)

        // Layer-shell Wayland discrete / value120 wheel notches also glide smoothly.
        var ls = LayerShellPointer.State.initial
        _ = LayerShellPointer.step(state: &ls, event: .axisSource(.wheel))
        _ = LayerShellPointer.step(state: &ls, event: .axisValue120(axis: .vertical, value120: 120))
        let effects = Array(LayerShellPointer.step(state: &ls, event: .frame(mods: .none, framed: true)))
        guard case .wheel(let w)? = effects.first else {
            Issue.record("layer-shell wheel")
            return
        }
        #expect(w.notch && !w.precise && abs(w.dy + 120) < 1e-3)
        app.wheelCore(w)
        #expect(app.frame())
        var mid2 = app.offset("list").0
        if mid2 == 120 {
            #expect(app.frame())
            mid2 = app.offset("list").0
        }
        #expect(mid2 > 120 && mid2 < 240, "layer-shell value120 notch must glide: \(mid2)")
        app.settle(30)
        #expect(abs(app.offset("list").0 - 240) < 1e-3)

        // Reduced motion jumps the full notch distance immediately.
        app.rt.reducedMotion = true
        app.notchDown()
        #expect(!app.frame(), "reduced motion must not animate wheel glide")
        #expect(abs(app.offset("list").0 - 360) < 1e-3)
    }

    @Test("trackpad_tests.rs trackpad_swipe_coasts_on_lift_and_settles_idle")
    func trackpadSwipeCoastsOnLiftAndSettlesIdle() {
        let log = SourceLog()
        let app = App((), view: { (_: Void, _: inout Cx<Void>) -> El<Void> in
            col().size(300, 300).child(
                col().key("list").size(300, 300)
                    .scroll(ScrollSpec(stickBottom: false))
                    .onScrollOffset { pos in log.sources.append(pos.source) }
                    .child(el().wFull().h(3000))
            )
        })
        log.sources.removeAll()

        // 160 pt swipe up over 48 ms (4 deltas of -40 pt at 16 ms intervals), then lift.
        app.pad(0, -40, .began)
        #expect(!app.frame(), "while fingers hold, no coast loop runs")
        for _ in 0..<3 {
            app.pad(0, -40, .changed)
            #expect(!app.frame())
        }
        #expect(abs(app.offset("list").0 - 160) < 1e-3)
        #expect(log.sources.contains(.direct))

        app.pad(0, 0, .ended)
        #expect(app.frame(), "lift with velocity must start momentum coast")
        let afterFirst = app.offset("list").0
        #expect(afterFirst > 160, "must coast past lift offset: \(afterFirst)")

        let frames = app.settle(400)
        let finalY = app.offset("list").0
        #expect(frames > 10 && finalY > 1000 && finalY < 1800, "expected natural coast ~1400 pt, got \(finalY) in \(frames) frames")
        #expect(log.sources.contains(.momentum))
        #expect(!app.frame(), "must stay idle after settling")
    }

    @Test("trackpad_tests.rs trackpad_pull_past_top_and_bottom_rubber_bands_holds_and_rebounds")
    func trackpadPullPastTopAndBottomRubberBandsHoldsAndRebounds() {
        let log = SourceLog()
        let app = App((), view: { (_: Void, _: inout Cx<Void>) -> El<Void> in
            col().size(300, 300).child(
                col().key("list").size(300, 300)
                    .scroll(ScrollSpec(stickBottom: false))
                    .onScrollOffset { pos in log.sources.append(pos.source) }
                    .child(el().wFull().h(900))
            )
        })
        #expect(app.max("list").0 == 600)

        // Pull 144 pt down at the top: rubber-bands to ~-62.7 pt and holds while fingers rest.
        app.pad(0, 48, .began)
        app.frame()
        app.pad(0, 48, .changed)
        app.frame()
        app.pad(0, 48, .changed)
        let pulled = app.offset("list").0
        #expect(pulled < -55 && pulled > -70, "expected rubber-band near -62.7 pt, got \(pulled)")

        // Rest fingers 150 ms: offset stays held at pulled position without drifting back.
        for _ in 0..<9 { #expect(!app.frame()) }
        #expect(abs(app.offset("list").0 - pulled) < 1e-3, "overscroll must hold while fingers rest")

        // Lift: springs smoothly back to 0 with EdgeReturn and settles idle.
        log.sources.removeAll()
        app.pad(0, 0, .ended)
        #expect(app.frame(), "lifting from overscroll must rebound")
        let mid = app.offset("list").0
        #expect(mid > pulled && mid < 0, "expected partial rebound in (\(pulled), 0), got \(mid)")
        app.settle(120)
        #expect(app.offset("list").0 == 0)
        #expect(log.sources.contains(.edgeReturn))

        // Scroll to bottom and pull past bottom end: rubber-bands past max and rebounds to max.
        app.scrollTo("list", y: 600)
        app.frame()
        #expect(app.offset("list").0 == 600)
        app.pad(0, -72, .began)
        app.frame()
        app.pad(0, -72, .changed)
        let pastBottom = app.offset("list").0
        #expect(pastBottom > 655 && pastBottom < 670, "expected bottom overscroll ~662.7 pt, got \(pastBottom)")
        app.pad(0, 0, .ended)
        app.settle(120)
        #expect(app.offset("list").0 == 600)
    }

    @Test("trackpad_tests.rs fast_swipe_into_edge_coasts_overshoots_and_settles_at_end")
    func fastSwipeIntoEdgeCoastsOvershootsAndSettlesAtEnd() {
        let app = Self.trackpadApp()
        app.scrollTo("list", y: 300)
        app.frame()

        // Fast swipe back toward top (positive dy decreases offset).
        app.pad(0, 60, .began)
        app.frame()
        app.pad(0, 60, .changed)
        app.frame()
        app.pad(0, 60, .changed)
        app.frame()
        app.pad(0, 0, .ended)

        var minY = Double.infinity
        for _ in 0..<240 {
            let moving = app.frame()
            minY = Swift.min(minY, app.offset("list").0)
            if !moving { break }
        }
        #expect(minY < -10, "fast coast into top must overshoot elastically, minY=\(minY)")
        #expect(app.offset("list").0 == 0, "must settle cleanly at 0")
    }

    @Test("trackpad_tests.rs resting_fingers_before_lift_skips_coast_when_in_bounds")
    func restingFingersBeforeLiftSkipsCoastWhenInBounds() {
        let app = Self.trackpadApp()
        app.pad(0, -40, .began)
        app.frame()
        app.pad(0, -40, .changed)
        // Rest 120 ms before lifting.
        app.frame(0.12)
        app.pad(0, 0, .ended)
        #expect(!app.frame(), "lifting after resting >= 100 ms must not coast")
        #expect(abs(app.offset("list").0 - 80) < 1e-3)
    }

    @Test("trackpad_tests.rs horizontal_trackpad_swipe_coasts_and_rubber_bands_at_ends")
    func horizontalTrackpadSwipeCoastsAndRubberBandsAtEnds() {
        let app = App((), size: Vec2(300, 200), pointer: Vec2(150, 100), view: { (_: Void, _: inout Cx<Void>) -> El<Void> in
            col().size(300, 200).child(
                row().key("strip").size(300, 200).scrollX().child(el().w(2000).h(200))
            )
        })

        // Pull past left edge (dx > 0 moves content right -> negative x offset).
        app.pad(50, 0, .began)
        app.frame()
        app.pad(50, 0, .changed)
        #expect(app.offset("strip").1 < -30, "must rubber-band past left edge")
        app.pad(0, 0, .ended)
        app.settle(120)
        #expect(app.offset("strip").1 == 0)

        // Fast horizontal swipe right (dx < 0 increases x offset) coasts on lift.
        app.pad(-40, 0, .began)
        app.frame()
        app.pad(-40, 0, .changed)
        app.frame()
        app.pad(-40, 0, .changed)
        app.frame()
        app.pad(0, 0, .ended)
        #expect(app.frame(), "horizontal swipe must coast")
        app.settle(300)
        #expect(app.offset("strip").1 > 500, "expected horizontal coast > 500 pt, got \(app.offset("strip").1)")
    }

    @Test("trackpad_tests.rs coasting_interrupts_immediately_on_next_trackpad_pointer_wheel_or_touch")
    func coastingInterruptsImmediatelyOnNextTrackpadPointerWheelOrTouch() {
        func startCoast(_ app: App<Void>) {
            app.pad(0, -50, .began)
            app.frame()
            app.pad(0, -50, .changed)
            app.frame()
            app.pad(0, 0, .ended)
            #expect(app.frame(), "coast must be active")
        }

        // 1. Primary pointer press halts in-bounds coast immediately.
        var app = Self.trackpadApp()
        startCoast(app)
        let atClick = app.offset("list").0
        app.rt.pointerDown(at: Vec2(150, 150), at: app.now)
        app.rt.pointerUp(at: Vec2(150, 150), at: app.now)
        // Input halts physical scrolling on the first frame. The independent
        // pixel-alignment correction may still ease to rest for up to eight.
        let correcting = app.frame()
        #expect(abs(app.offset("list").0 - atClick) < 1e-6)
        if correcting { #expect(app.settle(9) <= 7) }
        #expect(abs(app.offset("list").0 - atClick) < 1e-6)

        // 2. Next trackpad began catches coast without jumping, and ended releases cleanly.
        app = Self.trackpadApp()
        startCoast(app)
        let atCatch = app.offset("list").0
        app.pad(0, 0, .began)
        #expect(!app.frame(), "began must catch and hold coasting")
        #expect(abs(app.offset("list").0 - atCatch) < 1e-6)
        app.pad(0, 0, .ended)
        #expect(app.settle(10) <= 8)
        #expect(abs(app.offset("list").0 - atCatch) < 1e-6)

        // 3. Mouse wheel notch mid-coast cancels coast and hands off cleanly to the wheel curve.
        app = Self.trackpadApp()
        startCoast(app)
        let beforeNotch = app.offset("list").0
        app.notchDown()
        app.settle(40)
        #expect(abs(app.offset("list").0 - (beforeNotch + 120)) < 1.0,
                "wheel notch after coast must land at beforeNotch + 120 (\(beforeNotch + 120)), got \(app.offset("list").0)")

        // 4. Catching a rebounding overscrolled viewport starts panning with zero jump.
        app = Self.trackpadApp()
        app.pad(0, 120, .began)
        app.frame()
        app.pad(0, 0, .ended)
        #expect(app.frame())
        let midBounce = app.offset("list").0
        #expect(midBounce < -5)
        app.pad(0, 1, .began)
        let afterCatchPan = app.offset("list").0
        #expect(abs(afterCatchPan - midBounce) < 2.0, "catching mid-bounce must not jump: \(midBounce) -> \(afterCatchPan)")
    }

    @Test("trackpad_tests.rs reduced_motion_disables_trackpad_coast_rubber_band_and_snaps_mid_coast")
    func reducedMotionDisablesTrackpadCoastRubberBandAndSnapsMidCoast() {
        let app = Self.trackpadApp()
        app.rt.reducedMotion = true

        // Pulling past top clamps to 0 with no rubber-band.
        app.pad(0, 100, .began)
        app.frame()
        #expect(app.offset("list").0 == 0, "reduced motion must not rubber-band")
        app.pad(0, 0, .ended)
        #expect(!app.frame())

        // Fast swipe scrolls 1:1 and stops dead on lift.
        app.pad(0, -50, .began)
        app.frame()
        app.pad(0, -50, .changed)
        app.frame()
        app.pad(0, 0, .ended)
        #expect(!app.frame(), "reduced motion must disable trackpad coast")
        #expect(app.offset("list").0 == 100)

        // Enabling reduced motion mid-bounce settles immediately to the edge.
        app.rt.reducedMotion = false
        app.scrollTo("list", y: 0)
        app.frame()
        app.pad(0, 120, .began)
        app.frame()
        app.pad(0, 0, .ended)
        #expect(app.frame())
        #expect(app.offset("list").0 < -5)
        app.rt.reducedMotion = true
        #expect(!app.frame(), "reduced motion mid-bounce must settle immediately")
        #expect(app.offset("list").0 == 0)

        // App-side Cx reduced motion also disables trackpad coasting and rubber-band.
        let cx = App((), view: { (_: Void, cx: inout Cx<Void>) -> El<Void> in
            cx.reducedMotion(true)
            return col().size(300, 300).child(
                col().key("list").size(300, 300)
                    .scroll(ScrollSpec(stickBottom: false))
                    .child(el().wFull().h(3000))
            )
        })
        cx.pad(0, 100, .began)
        #expect(cx.offset("list").0 == 0, "Cx reduced motion must prevent rubber-band")
        cx.pad(0, -50, .changed)
        cx.frame()
        cx.pad(0, -50, .changed)
        cx.frame()
        cx.pad(0, 0, .ended)
        #expect(!cx.frame(), "Cx reduced motion must disable coast")
        #expect(cx.offset("list").0 == 100)
    }

    struct WheelClaim {
        var claim: Bool
        var seen: Int
    }

    @Test("trackpad_tests.rs on_wheel_handler_first_refusal_and_declined_queued_gesture_still_coasts")
    func onWheelHandlerFirstRefusalAndDeclinedGestureStillCoasts() {
        let app = App(WheelClaim(claim: true, seen: 0), view: { (_: WheelClaim, _: inout Cx<WheelClaim>) -> El<WheelClaim> in
            col().size(300, 300).child(
                col().key("list").size(300, 300)
                    .scroll(ScrollSpec(stickBottom: false))
                    .onWheel { (s: inout WheelClaim, _: WheelEvent, _: inout Tx) -> Bool in
                        s.seen += 1
                        return s.claim
                    }
                    .child(el().wFull().h(3000))
            )
        })

        // Claimed by onWheel: list stays at 0 and does not coast.
        app.pad(0, -50, .began)
        app.frame()
        app.pad(0, -50, .changed)
        app.frame()
        app.pad(0, 0, .ended)
        #expect(!app.frame())
        #expect(app.offset("list").0 == 0)
        #expect(app.rt.state.seen == 3)

        // Declined by onWheel (upstream's queued `Action::Wheel` path; Swift runs handlers at the
        // event): pans and coasts properly on lift.
        app.rt.update(at: app.now) { s, _ in s.claim = false }
        app.frame()
        app.pad(0, -50, .began)
        app.frame()
        app.pad(0, -50, .changed)
        app.frame()
        app.pad(0, 0, .ended)
        #expect(app.frame(), "declined gesture must coast on lift")
        app.settle(300)
        #expect(app.offset("list").0 > 300, "expected coast > 300 pt, got \(app.offset("list").0)")
    }

    @Test("trackpad_tests.rs nested_scrollers_chain_when_outer_has_room_and_rubber_band_when_both_at_end")
    func nestedScrollersChainWhenOuterHasRoomAndRubberBandWhenBothAtEnd() {
        let app = App((), view: { (_: Void, _: inout Cx<Void>) -> El<Void> in
            col().size(300, 300).child(
                col().key("outer").size(300, 300)
                    .scroll(ScrollSpec(stickBottom: false))
                    .child(el().wFull().h(100))
                    .child(
                        col().key("inner").size(300, 150)
                            .scroll(ScrollSpec(stickBottom: false))
                            .child(el().wFull().h(500))
                    )
                    .child(el().wFull().h(1000))
            )
        })
        // Outer scrolled down 80 pt, inner at top (0): pulling down over inner chains to outer.
        app.scrollTo("outer", y: 80)
        app.frame()
        app.pad(0, 40, .began, x: 150, y: 80)
        app.pad(0, 0, .ended, x: 150, y: 80)
        app.frame()
        #expect(app.offset("outer").0 == 40, "outer must take the scroll when it has room")
        #expect(app.offset("inner").0 == 0)

        // Both outer and inner at 0: pulling down over inner rubber-bands inner and rebounds.
        app.scrollTo("outer", y: 0)
        app.frame()
        app.pad(0, 100, .began)
        #expect(app.offset("inner").0 < -20, "inner must rubber-band when no ancestor has room")
        app.pad(0, 0, .ended)
        app.settle(120)
        #expect(app.offset("inner").0 == 0)
    }

    @Test("trackpad_tests.rs stick_bottom_unpins_on_trackpad_up_and_repins_when_coast_settles_at_bottom")
    func stickBottomUnpinsOnTrackpadUpAndRepinsWhenCoastSettlesAtBottom() {
        let app = App((), view: { (_: Void, _: inout Cx<Void>) -> El<Void> in
            col().size(300, 300).child(
                col().key("chat").size(300, 300)
                    .scroll(ScrollSpec(stickBottom: true))
                    .child(el().wFull().h(1200))
            )
        })
        #expect(app.pinned("chat"))

        // Swipe up into history unpins.
        app.pad(0, 100, .began)
        app.pad(0, 0, .ended)
        app.frame()
        #expect(!app.pinned("chat"))
        #expect(abs(app.offset("chat").0 - 800) < 1e-3)

        // Fast swipe back to bottom coasts into max, rebounds, and re-pins.
        app.pad(0, -50, .began)
        app.frame()
        app.pad(0, -50, .changed)
        app.frame()
        app.pad(0, 0, .ended)
        app.settle(240)
        #expect(app.offset("chat").0 == 900)
        #expect(app.pinned("chat"), "stick_bottom viewport must re-pin after settling at bottom")
    }

    @Test("trackpad_tests.rs focus_loss_rebounds_overscroll_and_rapid_double_swipe_starts_fresh_gesture")
    func focusLossReboundsOverscrollAndRapidDoubleSwipeStartsFreshGesture() {
        let app = Self.trackpadApp()
        // Focus loss while pulled past top must rebound instead of stranding offset < 0.
        app.pad(0, 120, .began)
        #expect(app.offset("list").0 < -30)
        app.rt.windowFocus(false, at: app.now)
        app.settle(120)
        #expect(app.offset("list").0 == 0)

        // Rapid double-swipe (< 50 ms apart) on Linux starts a fresh non-momentum gesture.
        app.rt.windowFocus(true, at: app.now)
        app.pad(0, -30, .began)
        app.pad(0, 0, .ended)
        app.frame() // 16 ms < MOMENTUM_GAP (50 ms)
        app.pad(0, -30, .began)
        #expect(!app.rt.inputMachines.wheelLock.momentum, "second swipe on Linux must not be misclassified as OS momentum")
        app.pad(0, -30, .changed)
        app.frame()
        app.pad(0, -30, .changed)
        app.pad(0, 0, .ended)
        #expect(app.frame(), "second rapid swipe must still coast on lift")
        app.settle(300)
        #expect(app.offset("list").0 > 200)
    }

    @Test("trackpad_tests.rs wayland_layer_shell_finger_scroll_coasts_and_bounces_end_to_end")
    func waylandLayerShellFingerScrollCoastsAndBouncesEndToEnd() {
        let app = Self.trackpadApp()
        var ls = LayerShellPointer.State.initial
        func sendFrame(_ axisValue: Double?, stop: Bool) {
            _ = LayerShellPointer.step(state: &ls, event: .axisSource(.finger))
            if let v = axisValue {
                _ = LayerShellPointer.step(state: &ls, event: .axis(axis: .vertical, value: v))
            }
            if stop {
                _ = LayerShellPointer.step(state: &ls, event: .axisStop(axis: .vertical))
            }
            for effect in LayerShellPointer.step(state: &ls, event: .frame(mods: .none, framed: true)) {
                guard case .wheel(let w) = effect else { continue }
                app.wheelCore(w)
            }
        }

        // Three Wayland finger frames scrolling down (positive Wayland axis = down -> 4.0 * 12 = 48 pt/frame).
        for _ in 0..<3 {
            sendFrame(4.0, stop: false)
            app.frame()
        }
        #expect(abs(app.offset("list").0 - 144) < 1e-2)
        sendFrame(nil, stop: true)
        #expect(app.frame(), "layer-shell finger lift must coast")
        app.settle(400)
        #expect(app.offset("list").0 > 1000, "layer-shell finger swipe must coast naturally, got \(app.offset("list").0)")
    }

    @Test("api.rs set_trackpad_momentum(false) mid-pan clamps overscroll; off by default keeps 1:1 phased scrolling")
    func turningMomentumOffMidPanClampsAndDefaultStaysOneToOne() {
        let app = Self.trackpadApp()
        app.pad(0, 90, .began)
        #expect(app.offset("list").0 < -20)
        app.rt.setTrackpadMomentum(false)
        #expect(app.offset("list").0 == 0, "turning momentum off clamps the pull back into bounds")
        #expect(app.rt.trackpadState == .idle)
        app.pad(0, 0, .ended)
        #expect(!app.frame())

        // Default (macOS, Windows, web, headless): phased precise deltas scroll 1:1 and stop dead.
        let plain = App((), momentum: false, view: Self.listView)
        plain.pad(0, 50, .began)
        #expect(plain.offset("list").0 == 0, "no rubber-band without synthesized momentum")
        plain.pad(0, -50, .changed)
        plain.frame()
        plain.pad(0, -50, .changed)
        plain.pad(0, 0, .ended)
        #expect(!plain.frame())
        #expect(plain.offset("list").0 == 100)
    }
}

extension Sync3355RuntimeScrollTrackpadTests {
    @Test("trackpad_tests.rs tx_set_trackpad_momentum_toggles_at_runtime_and_halts_in_flight_bounce_or_coast")
    func togglesMomentumWithoutWakingIdleWindowsAndClampsActiveGestures() {
        let app = Self.trackpadApp()
        let rt = app.rt
        #expect(!rt.updateIf { _, tx in tx.setTrackpadMomentum(false); return false })
        #expect(!rt.trackpadMomentum)
        #expect(!rt.updateIf { _, tx in tx.setTrackpadMomentum(true); return false })
        #expect(rt.trackpadMomentum)

        app.pad(0, -50, .began)
        app.frame()
        app.pad(0, -50, .changed)
        app.frame()
        app.pad(0, 0, .ended)
        #expect(app.frame())
        let midCoast = app.offset("list").0
        #expect(midCoast > 100)
        let changed = rt.updateIf { _, tx in tx.setTrackpadMomentum(false); return false }
        #expect(changed)
        #expect(!app.frame())
        #expect(app.offset("list").0 == midCoast)
        #expect(!rt.hasActiveTrackpadScroll)

        rt.update { _, tx in
            tx.scrollToInstant("list", x: 0, y: 0)
            tx.setTrackpadMomentum(true)
        }
        app.frame()
        app.pad(0, 120, .began)
        #expect(app.offset("list").0 < -20)
        let bounced = rt.updateIf { _, tx in tx.setTrackpadMomentum(false); return false }
        #expect(bounced)
        #expect(!app.frame())
        #expect(app.offset("list").0 == 0)
        #expect(!rt.hasActiveTrackpadScroll)
    }

    @Test func decliningWheelHandlerCanDisableMomentumForTheSameGesture() {
        let app = App((), view: { (_: Void, _: inout Cx<Void>) -> El<Void> in
            col().size(300, 300).child(
                col().key("list").size(300, 300)
                    .scroll(ScrollSpec(stickBottom: false))
                    .onWheel { (_: inout Void, _: WheelEvent, tx: inout Tx) -> Bool in
                        tx.setTrackpadMomentum(false)
                        return false
                    }
                    .child(el().wFull().h(3000))
            )
        })
        app.pad(0, 100, .began)
        app.pad(0, 0, .ended)
        #expect(!app.rt.trackpadMomentum)
        #expect(!app.frame())
        #expect(app.offset("list").0 == 0)
    }
}
