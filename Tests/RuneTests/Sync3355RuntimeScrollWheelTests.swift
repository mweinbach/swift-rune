import Foundation
import Testing
@testable import Rune
@testable import RuneMotion

/// Upstream sync 3355 (1f3a96306..dc55e616e), S1 scroll slice: `WheelCurve` / `WheelEase`,
/// runtime `Tx` wheel toggles and `Tx::scroll_to_with_hand` (a32871137,
/// `runtime/scroll/wheel_tests.rs`, `el/tx/cold_tests.rs`, `runtime/input/action_merge_tests.rs`).
@Suite("Upstream Sync 3355 Runtime Scroll: WheelCurve, wheel toggles & hand glides")
struct Sync3355RuntimeScrollWheelTests {
    private static let dt120: Double = 1.0 / 120.0
    private static let dt240: Double = 1.0 / 240.0
    private static let dt60: Double = 1.0 / 60.0

    private final class Clock {
        var t: Double = 0
        /// `Runtime::frame(dt)`: steps a frame `dt` on and reports whether it is still animating.
        @discardableResult
        func frame<S>(_ rt: Runtime<S>, _ dt: Double) -> Bool {
            t += dt
            _ = rt.frame(at: t)
            return rt.isAnimating
        }
    }

    /// `WheelEvent::new(dx, dy).at(x, y).notch(true)` (Rust's default leaves `precise` false).
    private static func notch(_ dx: Float, _ dy: Float, at x: Float, _ y: Float) -> WheelEvent {
        WheelEvent(dx: dx, dy: dy, precise: false, notch: true, x: x, y: y)
    }

    private static func scrollOffset<S>(_ rt: Runtime<S>, _ key: String) -> (y: Float, x: Float) {
        let path = rt.element(byKey: key)!.path
        let o = rt.scrollOffsets[path] ?? .zero
        return (o.y, o.x)
    }

    // MARK: - WheelEase unit tests

    @Test("wheel_tests: fast_start_reaches_early_milestones_faster_than_chromium_with_bounded_peak_step")
    func fastStartReachesEarlyMilestonesFasterThanChromium() {
        // 133-point notch (Windows 4 lines) sampled at 240 Hz.
        let notch = 133.0
        func measure(_ curve: WheelCurve) -> (Double, Double, Double) {
            var ease = WheelEase(from: 0, to: notch, scale: 1, curve: curve)
            var t = 0.0
            var t10: Double?
            var t50: Double?
            for _ in 0..<480 {
                ease.advance(dt: Self.dt240, catchUp: false)
                t += Self.dt240
                let v = ease.value
                if t10 == nil && v >= notch * 0.10 { t10 = t }
                if t50 == nil && v >= notch * 0.50 { t50 = t }
                if ease.isDone { break }
            }
            #expect(ease.isDone, "\(curve) must settle")
            #expect(abs(ease.value - notch) < 1e-6, "\(curve) must land at target")
            // Peak single-frame step at 120 Hz.
            var ease120 = WheelEase(from: 0, to: notch, scale: 1, curve: curve)
            var prev = ease120.value
            var peak = 0.0
            for _ in 0..<240 {
                ease120.advance(dt: Self.dt120, catchUp: false)
                let cur = ease120.value
                peak = max(peak, abs(cur - prev))
                prev = cur
                if ease120.isDone { break }
            }
            return (t10 ?? .infinity, t50 ?? .infinity, peak)
        }

        let (ch10, ch50, chPeak) = measure(.chromium)
        let (fs10, fs50, fsPeak) = measure(.fastStart)

        // FastStart (0.24 s critically damped spring): ~21 ms to 10%, ~65 ms to 50%.
        #expect(fs10 < 0.026, "FastStart 10% should be ~21 ms, got \(fs10 * 1000) ms")
        #expect(fs50 < 0.072, "FastStart 50% should be ~65 ms, got \(fs50 * 1000) ms")
        // Chromium: ~44–50 ms to 10%, ~99–104 ms to 50%.
        #expect(ch10 > 0.040 && ch50 > 0.095, "Chromium milestones: 10%=\(ch10 * 1000) ms, 50%=\(ch50 * 1000) ms")
        #expect(fs10 < ch10 * 0.65 && fs50 < ch50 * 0.75, "FastStart must lead Chromium early")
        // Peak step at 120 Hz stays near Chromium's (~10.7 pt/frame vs ~11 pt/frame).
        #expect(fsPeak <= chPeak + 1.5, "FastStart peak step \(fsPeak) pt should stay near Chromium \(chPeak) pt")
    }

    @Test("wheel_tests: custom_cubic_bezier_and_custom_spring_curves_and_sanitization")
    func customCubicBezierAndCustomSpringCurvesAndSanitization() {
        let notch = 120.0
        func progress(_ curve: WheelCurve, _ frames240: Int) -> Double {
            var ease = WheelEase(from: 0, to: notch, scale: 1, curve: curve)
            for _ in 0..<frames240 { ease.advance(dt: Self.dt240, catchUp: false) }
            return ease.value
        }

        // Ease-out custom Bézier starts much faster than Chromium ease-in-out at 50 ms.
        let ch = progress(.chromium, 12)
        let ezOut = progress(.cubicBezier(0.0, 0.0, 0.58, 1.0), 12)
        #expect(ezOut > ch + 10.0, "ease-out (\(ezOut)) must lead Chromium (\(ch)) at 50 ms")

        // Faster custom spring (0.15 s) leads FastStart (0.24 s) at 40 ms.
        let fs = progress(.fastStart, 10)
        let quick = progress(.spring(Spring(duration: 0.15, bounce: 0)), 10)
        #expect(quick > fs + 15.0, "0.15 s spring (\(quick)) must lead 0.24 s FastStart (\(fs)) at 40 ms")

        // Catch-up time on a fresh spring ease is ignored so idle sleep never jumps the offset.
        var freshSpring = WheelEase(from: 0, to: notch, scale: 1, curve: .fastStart)
        freshSpring.advance(dt: 5.0, catchUp: true)
        #expect(freshSpring.value == 0.0, "catch-up time before first frame must not advance fresh spring")
        #expect(!freshSpring.isDone)
        freshSpring.advance(dt: Self.dt120, catchUp: false)
        #expect(freshSpring.value > 0.0, "first real frame steps spring immediately")

        // Retargeting a spring nearer mid-flight stops cleanly without overshooting.
        var ease = WheelEase(from: 0, to: 400, scale: 1, curve: .fastStart)
        for _ in 0..<6 { ease.advance(dt: Self.dt120, catchUp: false) }
        let mid = ease.value
        #expect(mid > 20 && mid < 250)
        let nearer = mid + 25.0
        let retargeted = ease.retarget(to: nearer, scale: 1)
        #expect(retargeted)
        var maxSeen = mid
        for _ in 0..<240 {
            ease.advance(dt: Self.dt120, catchUp: false)
            maxSeen = max(maxSeen, ease.value)
            if ease.isDone { break }
        }
        #expect(ease.isDone)
        #expect(maxSeen <= nearer + 0.05, "critically damped wheel spring must not overshoot nearer target \(nearer): max \(maxSeen)")
        #expect(ease.value == nearer)

        // follow() shifts a spring ease cleanly without changing its displacement or velocity.
        var followed = WheelEase(from: 100, to: 220, scale: 1, curve: .fastStart)
        followed.advance(dt: Self.dt120, catchUp: false)
        let before = followed.value
        let vBefore = followed.velocity
        followed.applied(before)
        followed.follow(offset: before + 30)
        #expect(abs(followed.value - (before + 30)) < 1e-4)
        #expect(abs(followed.velocity - vBefore) < 1e-3)
        #expect(abs(followed.target - 250) < 1e-6)

        // Non-finite Bézier and invalid Spring parameters fall back safely without crashing.
        var badBez = WheelEase(from: 0, to: notch, scale: 1, curve: .cubicBezier(.nan, 0.0, 0.5, 1.0))
        for _ in 0..<120 {
            badBez.advance(dt: Self.dt60, catchUp: false)
            if badBez.isDone { break }
        }
        #expect(badBez.isDone && badBez.value.isFinite)

        var invalid = Spring()
        invalid.duration = 0.0
        invalid.bounce = 2.0
        var badSpring = WheelEase(from: 0, to: notch, scale: 1, curve: .spring(invalid))
        for _ in 0..<120 {
            badSpring.advance(dt: Self.dt60, catchUp: false)
            if badSpring.isDone { break }
        }
        #expect(badSpring.isDone && badSpring.value.isFinite)
        #expect(WheelCurve.default == .chromium)
        #expect(WheelCurve.fastStartSpring == Spring(duration: 0.24, bounce: 0))
    }

    // MARK: - Tx toggles (`cold_tests.rs`, `action_merge_tests.rs`)

    @Test("cold_tests/action_merge_tests: scroll_to_with_hand is frame work; wheel toggles merge later-wins")
    func txWheelRequestsAndMerge() {
        var hand = Tx()
        hand.scrollToWithHand("list", x: 0, y: 10, spring: WheelCurve.fastStartSpring)
        #expect(hand.scrollOffsetRequests.count == 1)
        #expect(hand.scrollOffsetRequests[0].hand)
        #expect(hand.scrollOffsetRequests[0].glide == WheelCurve.fastStartSpring)
        var programmatic = Tx()
        programmatic.scrollToWith("list", x: 0, y: 10, spring: WheelCurve.fastStartSpring)
        #expect(!programmatic.scrollOffsetRequests[0].hand)

        var base = Tx()
        base.setWheelGlide(true)
        base.setWheelCurve(.fastStart)
        var later = Tx()
        later.setWheelGlide(false)
        base.merge(later)
        #expect(base.wheelGlideRequest == false, "the later wheel_glide wins")
        #expect(base.wheelCurveRequest == .fastStart, "an unset wheel_curve keeps the earlier one")
    }

    @Test("wheel_tests: tx_set_wheel_glide_and_curve_toggle_at_runtime_and_land_in_flight_ease")
    func txSetWheelGlideAndCurveToggleAtRuntime() {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(200, 200), pixelScale: 1.0, systemDark: true) { _, _ in
            col().size(200, 200)
                .child(col().key("board").size(200, 200).scrollXY().child(el().size(2000, 2000)))
        }
        let clock = Clock()
        _ = rt.frame(at: 0)
        rt.pointerMove(to: Vec2(100, 100), at: clock.t)

        // Toggling while idle asks for no frame.
        #expect(!rt.updateIf(at: clock.t) { _, tx in tx.setWheelGlide(false); return false })
        #expect(!rt.wheelGlide)

        // With glide off, a whole notch lands immediately with zero ease frames.
        rt.wheelEvent(Self.notch(0, -120, at: 100, 100), now: clock.t)
        #expect(!clock.frame(rt, Self.dt60), "glide off lands notch immediately")
        #expect(Self.scrollOffset(rt, "board").y == 120)

        // Re-enable glide and switch to FastStart via Tx.
        #expect(!rt.updateIf(at: clock.t) { _, tx in
            tx.setWheelGlide(true)
            tx.setWheelCurve(.fastStart)
            return false
        })
        #expect(rt.wheelGlide)
        #expect(rt.wheelCurve == .fastStart)

        // Notch starts easing immediately on the first frame under FastStart.
        rt.wheelEvent(Self.notch(0, -120, at: 100, 100), now: clock.t)
        #expect(clock.frame(rt, Self.dt60), "FastStart notch animates")
        let afterFirst = Self.scrollOffset(rt, "board").y
        #expect(afterFirst > 120 && afterFirst < 240, "FastStart moves on first frame: \(afterFirst)")

        // Turning glide off mid-ease marks stale and lands at target.
        #expect(rt.updateIf(at: clock.t) { _, tx in tx.setWheelGlide(false); return false }, "active wheel ease needs a landing frame")
        #expect(!clock.frame(rt, Self.dt60), "mid-ease setWheelGlide(false) lands immediately")
        #expect(Self.scrollOffset(rt, "board").y == 240)

        // Unclaimed onWheel handler setting curve/glide applies to that very wheel event.
        let rt2 = Runtime<Int>(state: 0, viewport: Vec2(200, 200), pixelScale: 1.0, systemDark: true) { _, _ in
            col().size(200, 200).child(
                col().key("board").size(200, 200).scroll(ScrollSpec())
                    .onWheel { _, _, tx in
                        tx.setWheelGlide(false)
                        return false
                    }
                    .child(el().size(200, 2000))
            )
        }
        let clock2 = Clock()
        _ = rt2.frame(at: 0)
        rt2.pointerMove(to: Vec2(100, 100), at: clock2.t)
        rt2.wheelEvent(Self.notch(0, -120, at: 100, 100), now: clock2.t)
        #expect(!clock2.frame(rt2, Self.dt60), "unclaimed onWheel calling setWheelGlide(false) lands the same event")
        #expect(Self.scrollOffset(rt2, "board").y == 120)
    }

    @Test("wheel_tests: app_wheel_curve_configures_runtime_on_both_axes")
    func appWheelCurveConfiguresRuntimeOnBothAxes() {
        let app = App<Int>(title: "wheel-curve", size: Vec2(200, 200), state: 0) { _, _ in
            col().size(200, 200)
                .child(col().key("board").size(200, 200).scrollXY().child(el().size(2000, 2000)))
        }
        #expect(app.wheelCurveSetting == .chromium)
        let rt = app.wheelCurve(.fastStart).makeRuntime(viewport: Vec2(200, 200), pixelScale: 1.0, systemDark: true)
        let clock = Clock()
        _ = rt.frame(at: 0)
        #expect(rt.wheelCurve == .fastStart)
        #expect(rt.wheelGlide)

        // Horizontal notch uses FastStart and moves on its first frame.
        rt.wheelEvent(Self.notch(-120, 0, at: 100, 100), now: clock.t)
        #expect(clock.frame(rt, Self.dt60))
        let x1 = Self.scrollOffset(rt, "board").x
        #expect(x1 > 0 && x1 < 120, "horizontal FastStart moves on first frame: \(x1)")
        for _ in 0..<120 { if !clock.frame(rt, Self.dt60) { break } }
        #expect(Self.scrollOffset(rt, "board").x == 120)
    }

    // MARK: - Hover hold and hand glides

    private final class ScrollLog: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [Bool] = []
        func append(_ byHand: Bool) { lock.lock(); entries.append(byHand); lock.unlock() }
        func clear() { lock.lock(); entries.removeAll(); lock.unlock() }
        var all: [Bool] { lock.lock(); defer { lock.unlock() }; return entries }
    }

    private struct HandState {
        var hoverChanges: [HoverChange] = []
        var clicks: [Int] = []
        var useHand = false
    }

    private struct HoverChange: Equatable {
        var row: Int
        var inside: Bool
    }

    private static func interactiveList(_ s: HandState, log: ScrollLog) -> El<HandState> {
        let rows: El<HandState> = col().key("rows").wFull().children((0..<40).map { k in
            el().key("r\(k)").wFull().h(20)
                .onHoverChange { st, inside, _ in st.hoverChanges.append(HoverChange(row: k, inside: inside)) }
                .onClick { st in st.clicks.append(k) }
        })
        var list: El<HandState> = col().key("scroll").size(200, 200).scroll(ScrollSpec())
            // Swift reports a hand's move as `scrollWatchState().scrolled` (upstream
            // `ScrollPos::source == ScrollSource::Direct`).
            .onScrollOffset { _ in log.append(scrollWatchState().scrolled) }
            .child(rows)
        if s.useHand {
            list = list.onWheel { _, ev, tx in
                tx.scrollToWithHand("scroll", x: 0, y: max(-ev.dy, 0), spring: WheelCurve.fastStartSpring)
                return true
            }
        }
        return col().size(200, 200).child(list)
    }

    private static func makeHandRuntime(_ state: HandState = HandState(), log: ScrollLog = ScrollLog()) -> Runtime<HandState> {
        Runtime<HandState>(state: state, viewport: Vec2(200, 200), pixelScale: 1.0, systemDark: true) { s, _ in
            interactiveList(s, log: log)
        }
    }

    @Test("wheel_tests: wheel_notch_from_rest_holds_entries_until_ease_settles")
    func wheelNotchFromRestHoldsEntriesUntilEaseSettles() throws {
        let rt = Self.makeHandRuntime()
        let clock = Clock()
        _ = rt.frame(at: 0)
        rt.pointerMove(to: Vec2(100, 110), at: clock.t)
        clock.frame(rt, Self.dt120)
        clock.frame(rt, Self.dt120)
        #expect(rt.state.hoverChanges == [HoverChange(row: 5, inside: true)], "hovering r5 at rest")

        rt.wheelEvent(Self.notch(0, -200, at: 100, 110), now: clock.t)
        #expect(!rt.hoverHold.released)
        var easeFrames = 0
        for _ in 0..<120 {
            clock.frame(rt, Self.dt120)
            guard rt.hasActiveWheelGlides else { break }
            easeFrames += 1
            #expect(!rt.state.hoverChanges.contains { $0.inside && $0.row != 5 })
        }
        #expect(easeFrames > 3)
        let changes = [HoverChange(row: 5, inside: true), HoverChange(row: 5, inside: false)]
        #expect(rt.state.hoverChanges == changes)
        let due = try #require(rt.motionWakeDeadline())
        clock.frame(rt, max(0, due - clock.t))
        clock.frame(rt, Self.dt120)
        #expect(rt.state.hoverChanges == changes + [HoverChange(row: 15, inside: true)])
        #expect(!rt.hoverHold.held)
        #expect(rt.motionWakeDeadline() == nil)
    }

    @Test("wheel_tests: horizontal_wheel_notch_from_rest_holds_entries_until_ease_settles")
    func horizontalWheelNotchFromRestHoldsEntriesUntilEaseSettles() throws {
        let rt = Runtime<[HoverChange]>(state: [], viewport: Vec2(200, 100), pixelScale: 1.0, systemDark: true) { _, _ in
            let strip: El<[HoverChange]> = row().hFull().children((0..<30).map { k in
                el().key("t\(k)").size(40, 100)
                    .onHoverChange { s, inside, _ in s.append(HoverChange(row: k, inside: inside)) }
            })
            return col().size(200, 100).child(col().key("strip").size(200, 100).scrollX().child(strip))
        }
        let clock = Clock()
        _ = rt.frame(at: 0)
        rt.pointerMove(to: Vec2(100, 50), at: clock.t)
        clock.frame(rt, Self.dt120)
        clock.frame(rt, Self.dt120)
        #expect(rt.state == [HoverChange(row: 2, inside: true)])

        rt.wheelEvent(Self.notch(-200, 0, at: 100, 50), now: clock.t)
        #expect(!rt.hoverHold.released)
        var easeFrames = 0
        for _ in 0..<120 {
            clock.frame(rt, Self.dt120)
            guard rt.hasActiveWheelGlides else { break }
            easeFrames += 1
            #expect(!rt.state.contains { $0.inside && $0.row != 2 })
        }
        #expect(easeFrames > 3)
        let changes = [HoverChange(row: 2, inside: true), HoverChange(row: 2, inside: false)]
        #expect(rt.state == changes)
        let due = try #require(rt.motionWakeDeadline())
        clock.frame(rt, max(0, due - clock.t))
        clock.frame(rt, Self.dt120)
        #expect(rt.state == changes + [HoverChange(row: 7, inside: true)])
        #expect(!rt.hoverHold.held)
        #expect(rt.motionWakeDeadline() == nil)
    }

    @Test("wheel_tests: scroll_to_with_hand_releases_hover_cancels_press_and_reports_direct")
    func scrollToWithHandReleasesHoverCancelsPressAndReportsDirect() {
        // 1. Hover follows rows mid-glide and onScrollOffset sees the moves as by hand.
        let log = ScrollLog()
        let rt = Self.makeHandRuntime(HandState(useHand: true), log: log)
        let clock = Clock()
        _ = rt.frame(at: 0)
        rt.pointerMove(to: Vec2(100, 110), at: clock.t)
        clock.frame(rt, Self.dt120)
        clock.frame(rt, Self.dt120)
        #expect(rt.state.hoverChanges == [HoverChange(row: 5, inside: true)])
        log.clear()

        // App claims wheel in onWheel and glides with Tx.scrollToWithHand.
        rt.wheelEvent(Self.notch(0, -200, at: 100, 110), now: clock.t)
        var changedMidGlide = false
        var glideFrames = 0
        for _ in 0..<240 {
            clock.frame(rt, Self.dt120)
            if !rt.scrollGlidingPaths.isEmpty {
                glideFrames += 1
                if rt.state.hoverChanges.count > 1 { changedMidGlide = true }
            } else {
                break
            }
        }
        #expect(glideFrames > 5, "scrollToWithHand must glide across frames")
        #expect(changedMidGlide, "scrollToWithHand must release hover hold mid-glide: \(rt.state.hoverChanges)")
        #expect(rt.state.hoverChanges.last == HoverChange(row: 15, inside: true))
        let scrolls = log.all
        #expect(!scrolls.isEmpty)
        #expect(scrolls.allSatisfy { $0 }, "scrollToWithHand must report its moves as by hand: \(scrolls)")

        // After the hand glide settles, a regular programmatic scrollToWith still holds hover.
        clock.frame(rt, Self.dt120)
        rt.state.hoverChanges.removeAll()
        rt.update(at: clock.t) { _, tx in tx.scrollToWith("scroll", x: 0, y: 0, spring: WheelCurve.fastStartSpring) }
        var midProgChanges = 0
        for _ in 0..<240 {
            clock.frame(rt, Self.dt120)
            if !rt.scrollGlidingPaths.isEmpty {
                midProgChanges += rt.state.hoverChanges.count
            } else {
                break
            }
        }
        #expect(midProgChanges == 0, "regular programmatic glide still holds hover until settled")

        // 2. A held press inside the scrolled viewport is cancelled by scrollToWithHand (so
        // releasing after scrolling does not click), whereas programmatic scrollToWith keeps it.
        func runPressCase(hand: Bool) -> [Int] {
            let rt = Self.makeHandRuntime()
            let clock = Clock()
            _ = rt.frame(at: 0)
            rt.pointerMove(to: Vec2(100, 110), at: clock.t)
            rt.pointerDown(at: Vec2(100, 110), at: clock.t)
            clock.frame(rt, Self.dt120)
            rt.update(at: clock.t) { _, tx in
                if hand {
                    tx.scrollToWithHand("scroll", x: 0, y: 200, spring: WheelCurve.fastStartSpring)
                } else {
                    tx.scrollToWith("scroll", x: 0, y: 200, spring: WheelCurve.fastStartSpring)
                }
            }
            for _ in 0..<5 { clock.frame(rt, Self.dt120) }
            rt.pointerUp(at: Vec2(100, 110), at: clock.t)
            clock.frame(rt, Self.dt120)
            return rt.state.clicks
        }
        #expect(runPressCase(hand: true).isEmpty, "scrollToWithHand must cancel held press inside scrolled viewport")
        #expect(runPressCase(hand: false) == [5], "programmatic scrollToWith preserves held press")

        // 3. Under reduced motion, scrollToWithHand jumps without arming the hover-hold nudge
        // and cancels the press.
        let rtRm = Self.makeHandRuntime()
        rtRm.setSystemReducedMotion(true)
        let clockRm = Clock()
        _ = rtRm.frame(at: 0)
        rtRm.pointerMove(to: Vec2(100, 110), at: clockRm.t)
        rtRm.pointerDown(at: Vec2(100, 110), at: clockRm.t)
        clockRm.frame(rtRm, Self.dt120)
        rtRm.update(at: clockRm.t) { _, tx in tx.scrollToWithHand("scroll", x: 0, y: 200, spring: WheelCurve.fastStartSpring) }
        clockRm.frame(rtRm, Self.dt120)
        #expect(Self.scrollOffset(rtRm, "scroll").y == 200)
        #expect(!rtRm.hoverHold.held, "reduced-motion hand scroll must not hold hover")
        rtRm.pointerUp(at: Vec2(100, 110), at: clockRm.t)
        clockRm.frame(rtRm, Self.dt120)
        #expect(rtRm.state.clicks.isEmpty, "reduced-motion hand scroll must cancel held press")
    }
}
