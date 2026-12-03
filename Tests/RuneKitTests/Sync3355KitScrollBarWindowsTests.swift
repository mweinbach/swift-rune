import Foundation
import Testing
@testable import RuneKit
@testable import Rune
@testable import RuneMotion

/// Ports `crates/rune-kit/src/scroll_bar/windows_tests.rs` and the `scroll_bar/tests.rs` hunks of
/// upstream 5aeff50b6 (`ScrollBarStyle::windows` preset, arrow buttons, Shift+click jump, and
/// horizontal track paging).
@MainActor
@Suite("Sync3355 Kit ScrollBar Windows Tests")
struct Sync3355KitScrollBarWindowsTests {

    // MARK: - Helpers (`scroll_bar/tests.rs::{frames, info, rect, opacity, top}`)

    private final class Runs: @unchecked Sendable { var count = 0 }

    private nonisolated static func winView(_ rows: Int, runs: Runs? = nil) -> El<Int> {
        runs?.count += 1
        let k = Kit.neutral(dark: true)
        return col().size(200.0, 100.0).child(
            col()
                .key("scroll")
                .wFull()
                .h(100.0)
                .scroll(stickBottom: false)
                .child(col().children((0..<rows).map { i in el().key("row\(i)").wFull().h(20.0) }))
                .scrollBarStyled(.windows(k))
        )
    }

    private func info<S>(_ rt: Runtime<S>, _ key: String) throws -> ElementInfo {
        try #require(rt.elements().first { !$0.exiting && $0.key == key }, "Missing element \(key)")
    }

    private func findUnder<S>(_ rt: Runtime<S>, _ trackKey: String, _ childKey: String) throws -> ElementInfo {
        try #require(
            rt.elements().first { !$0.exiting && $0.key == childKey && ($0.path.contains("/\(trackKey)/") || $0.path.contains("/@\(trackKey)/")) },
            "Missing \(trackKey)/\(childKey)"
        )
    }

    private func rect<S>(_ rt: Runtime<S>, _ key: String) throws -> [Float] {
        try info(rt, key).rect
    }

    private func opacity<S>(_ rt: Runtime<S>, _ key: String) throws -> Float {
        try info(rt, key).opacity
    }

    private func top<S>(_ rt: Runtime<S>) throws -> Float {
        try rect(rt, "row0")[1]
    }

    private func frames<S>(_ rt: Runtime<S>, _ n: Int, now: inout Double) {
        for _ in 0..<n {
            now += 1.0 / 60.0
            _ = rt.frame(at: now)
        }
    }

    private func near(_ a: Float, _ b: Float, _ eps: Float = 0.01) -> Bool {
        abs(a - b) <= eps
    }

    private func nearRect(_ a: [Float], _ b: [Float], _ eps: Float = 0.01) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= eps }
    }

    // MARK: - windows_tests.rs

    @Test("Windows preset matches measured metrics and leaves fromKit unchanged (windows_tests.rs)")
    func windowsPresetMatchesMeasuredMetricsAndLeavesFromKitUnchanged() throws {
        let k = Kit.neutral(dark: true)
        // Default `fromKit` metrics must not move.
        let kitStyle = KitScrollBarStyle.fromKit(k)
        #expect(kitStyle.strip() == ScrollBarMetrics.stripWidth)
        #expect(kitStyle.width == ScrollBarMetrics.thumbWidth)
        #expect(kitStyle.hoverWidth == ScrollBarMetrics.thumbHoverWidth)
        #expect(kitStyle.minThumb == ScrollBarMetrics.minThumbLength)
        #expect(kitStyle.arrow == 0.0)
        #expect(kitStyle.resolvedThumbRadius == ScrollBarMetrics.thumbHoverWidth / 2.0)

        // Windows 11 measured metrics: 17 px strip, 17 px arrows, 6 px centred thumb, >= 17 px long, 2 px radius.
        let rt = Runtime(state: 20, viewport: Vec2(200, 100), pixelScale: 1.0, systemDark: true) { rows, _ in
            Self.winView(rows)
        }
        // Always shown even when the system preference is WhenScrolling.
        rt.setSystemScrollBars(.whenScrolling)
        var now = 0.0
        _ = rt.frame(at: now)
        frames(rt, 2, now: &now)

        let bar = try info(rt, "scroll-bar")
        let up = try info(rt, "arrow-start")
        let down = try info(rt, "arrow-end")
        let thumb = try info(rt, "thumb")

        #expect(nearRect(bar.rect, [183.0, 0.0, ScrollBarMetrics.windowsStrip, 100.0]), "17 pt strip flush along right edge: \(bar.rect)")
        #expect(bar.opacity == 1.0, "always shown while overflowing")
        #expect(bar.fill == k.c.layer02, "trough fill from kit")

        #expect(nearRect(up.rect, [183.0, 0.0, ScrollBarMetrics.windowsStrip, ScrollBarMetrics.windowsArrow]), "17x17 start arrow at top: \(up.rect)")
        #expect(nearRect(down.rect, [183.0, 83.0, ScrollBarMetrics.windowsStrip, ScrollBarMetrics.windowsArrow]), "17x17 end arrow at bottom: \(down.rect)")
        #expect(up.textColor == k.c.iconMuted)
        #expect(down.textColor == k.c.iconMuted)

        // Thumb track is 100 - 34 = 66 pt; viewport is 100 of 400 -> 66 * 0.25 = 16.5, clamped to min 17 pt.
        #expect(nearRect(thumb.rect, [188.5, 17.0, ScrollBarMetrics.windowsThumb, ScrollBarMetrics.windowsMinThumb]), "6 pt thumb centred in 17 pt strip, min 17 pt: \(thumb.rect)")
        #expect(thumb.radius == ScrollBarMetrics.windowsRadius, "2 pt corner radius")
        #expect(thumb.fill == k.c.iconMuted)

        // At the end of the list, thumb lands flush above the bottom arrow.
        rt.wheel(WheelEvent(dy: -10_000.0), at: Vec2(100.0, 50.0), now: now)
        frames(rt, 20, now: &now)
        let endThumb = try rect(rt, "thumb")
        #expect(near(endThumb[1] + endThumb[3], 83.0), "thumb ends flush with bottom arrow: \(endThumb)")

        // When content fits, strip, arrows and thumb collapse to zero extent (upstream updates the
        // same runtime to 3 rows; a fresh 3-row runtime exercises the same fit path).
        let fits = Runtime(state: 3, viewport: Vec2(200, 100), pixelScale: 1.0, systemDark: true) { rows, _ in
            Self.winView(rows)
        }
        var fnow = 0.0
        _ = fits.frame(at: fnow)
        frames(fits, 2, now: &fnow)
        #expect(try rect(fits, "scroll-bar")[3] == 0.0)
        #expect(try rect(fits, "arrow-start")[3] == 0.0)
        #expect(try rect(fits, "arrow-end")[3] == 0.0)
        #expect(try rect(fits, "thumb")[3] == 0.0)
    }

    @Test("Windows arrow buttons step, repeat, highlight and scroll with zero commits (windows_tests.rs)")
    func windowsArrowButtonsStepRepeatHighlightAndScrollWithZeroCommits() throws {
        let k = Kit.neutral(dark: true)
        let runs = Runs()
        // 40 rows (800 pt tall in a 100 pt viewport -> max 700 pt) gives plenty of room for both
        // down and up hold-repeat sequences without hitting either clamp.
        let rt = Runtime(state: 40, viewport: Vec2(200, 100), pixelScale: 1.0, systemDark: true) { rows, _ in
            Self.winView(rows, runs: runs)
        }
        rt.checkLiveOnly(false)
        var now = 0.0
        _ = rt.frame(at: now)
        frames(rt, 2, now: &now)
        let baseRuns = runs.count
        let baseCommits = rt.viewCommitCount
        let step = ScrollBarMetrics.arrowStep

        // Hovering bottom arrow highlights it without highlighting top arrow or thumb.
        rt.pointerMove(to: Vec2(191.0, 91.0), at: now)
        frames(rt, 30, now: &now)
        #expect(try info(rt, "arrow-end").fill == k.c.hover)
        #expect(try info(rt, "arrow-end").textColor == k.c.iconBase)
        #expect(try info(rt, "arrow-start").fill == Color.transparent)
        #expect(try info(rt, "thumb").fill == k.c.iconMuted, "hovering arrow leaves thumb at rest")

        // Holding bottom arrow shows pressed fill while held, steps once immediately, then repeats
        // after PAGE_DELAY (300 ms) every PAGE_EVERY (60 ms). Upstream's nanosecond `Duration`
        // clock lands 18 frames just short of 300 ms, so its 30-frame (500 ms) hold runs 1 initial
        // step + 3 repeats (-160 pt); this runtime's press-repeat machine fires within 1 us of its
        // deadline, so the repeats land on frames 18, 22, 26 and 30: 1 + 4 = 5 steps (-200 pt).
        // Every later position below converges back onto upstream's (paused at -ARROW_STEP).
        rt.pointerDown(at: Vec2(191.0, 91.0), at: now)
        frames(rt, 30, now: &now)
        #expect(try info(rt, "arrow-end").fill == k.c.pressed, "held arrow shows pressed fill")
        #expect(try info(rt, "thumb").fill == k.c.iconMuted, "pressing arrow leaves thumb at rest")
        rt.pointerUp(at: Vec2(191.0, 91.0), at: now)
        frames(rt, 10, now: &now)
        let afterHold = try top(rt)
        #expect(afterHold == -5.0 * step, "30-frame hold runs initial step + 4 repeats: \(afterHold)")

        // Single short click on bottom arrow steps down by exactly ARROW_STEP (40 pt).
        rt.pointerDown(at: Vec2(191.0, 91.0), at: now)
        frames(rt, 1, now: &now)
        #expect(try top(rt) == -6.0 * step)
        rt.pointerUp(at: Vec2(191.0, 91.0), at: now)
        frames(rt, 10, now: &now)
        #expect(try top(rt) == -6.0 * step, "releasing stops stepping")

        // Holding top arrow from -240 pt (6 up-steps of room) waits PAGE_DELAY then repeats up,
        // and dragging off pauses repeat well before reaching 0.
        rt.pointerMove(to: Vec2(191.0, 8.0), at: now)
        rt.pointerDown(at: Vec2(191.0, 8.0), at: now)
        frames(rt, 10, now: &now)
        #expect(try top(rt) == -5.0 * step, "one up-step immediately, waits before repeating")
        frames(rt, 20, now: &now)
        let pausedAt = try top(rt)
        #expect(pausedAt == -step, "30-frame top-arrow hold runs initial step + 4 repeats: \(pausedAt)")
        rt.pointerMove(to: Vec2(100.0, 50.0), at: now)
        frames(rt, 30, now: &now)
        #expect(try top(rt) == pausedAt, "dragging off top arrow pauses repeat")
        rt.pointerUp(at: Vec2(100.0, 50.0), at: now)
        frames(rt, 2, now: &now)

        // Step down once so we can verify top arrow steps back up by exactly ARROW_STEP.
        rt.pointerMove(to: Vec2(191.0, 91.0), at: now)
        rt.pointerDown(at: Vec2(191.0, 91.0), at: now)
        frames(rt, 1, now: &now)
        rt.pointerUp(at: Vec2(191.0, 91.0), at: now)
        frames(rt, 2, now: &now)
        #expect(try top(rt) == -2.0 * step)
        rt.pointerMove(to: Vec2(191.0, 8.0), at: now)
        rt.pointerDown(at: Vec2(191.0, 8.0), at: now)
        frames(rt, 1, now: &now)
        rt.pointerUp(at: Vec2(191.0, 8.0), at: now)
        frames(rt, 2, now: &now)
        #expect(try top(rt) == -step)

        // Wheel over an arrow button still scrolls the viewport.
        rt.wheel(WheelEvent(dy: -20.0), at: Vec2(191.0, 8.0), now: now)
        frames(rt, 2, now: &now)
        #expect(try top(rt) == -step - 20.0)

        #expect(runs.count == baseRuns && rt.viewCommitCount == baseCommits, "zero view commits")
    }

    @Test("Windows track pages on plain or Alt click and jumps on Shift click (windows_tests.rs)")
    func windowsTrackPagesOnPlainOrAltClickAndJumpsOnShiftClick() throws {
        func run(_ y: Float, _ mods: Mods, _ hold: Int) throws -> Float {
            let rt = Runtime(state: 20, viewport: Vec2(200, 100), pixelScale: 1.0, systemDark: true) { rows, _ in
                Self.winView(rows)
            }
            rt.checkLiveOnly(false)
            var now = 0.0
            _ = rt.frame(at: now)
            frames(rt, 2, now: &now)
            rt.pointerMove(to: Vec2(191.0, y), mods: mods, at: now)
            rt.pointerDown(at: Vec2(191.0, y), mods: mods, at: now)
            frames(rt, hold, now: &now)
            rt.pointerUp(at: Vec2(191.0, y), mods: mods, at: now)
            frames(rt, 10, now: &now)
            return try top(rt)
        }

        // y = 74 is between thumb bottom (34) and bottom arrow top (83).
        let once = try run(74.0, Mods(), 1)
        #expect(once == -90.0, "plain track click pages down once: \(once)")
        let held = try run(74.0, Mods(), 60)
        #expect(held == -270.0, "held track click stops once thumb reaches pointer: \(held)")
        let heldEnd = try run(81.0, Mods(), 60)
        #expect(heldEnd == -300.0, "held near track end pages all the way to max: \(heldEnd)")
        let alt = try run(74.0, Mods(alt: true), 1)
        #expect(alt == -90.0, "Alt/Option+click does not jump on Windows preset: \(alt)")

        // Shift+click centres the thumb at y = 74 (track local 57 -> thumb top 57 - 8.5 = 48.5;
        // travel = 66 - 17 = 49 -> offset = 48.5 / 49 * 300 ~= 296.94).
        let jumped = try run(74.0, Mods(shift: true), 1)
        let expected: Float = -(48.5 / 49.0 * 300.0)
        #expect(abs(jumped - expected) < 0.25, "Shift+click centres thumb at click: got \(jumped), expected \(expected)")
    }

    @Test("Windows horizontal, RTL and xy corner work with arrows (windows_tests.rs)")
    func windowsHorizontalRtlAndXYCornerWorkWithArrows() throws {
        // 1. Horizontal LTR: left/right arrows, track paging, Shift+click jump.
        func hView(_ rtl: Bool) -> El<Bool> {
            let k = Kit.neutral(dark: true)
            return col().size(200.0, 100.0).dir(rtl ? .rtl : .ltr).child(
                row()
                    .key("hscroll")
                    .wFull()
                    .h(100.0)
                    .scrollX()
                    .child(el().key("wide").w(600.0).h(100.0))
                    .scrollBarStyled(KitScrollBarStyle.windows(k).horizontal())
            )
        }
        let step = ScrollBarMetrics.arrowStep

        let rt = Runtime(state: false, viewport: Vec2(200, 100), pixelScale: 1.0, systemDark: true) { rtl, _ in hView(rtl) }
        var now = 0.0
        _ = rt.frame(at: now)
        frames(rt, 2, now: &now)
        #expect(nearRect(try rect(rt, "scroll-bar"), [0.0, 83.0, 200.0, 17.0]), "\(String(describing: try? rect(rt, "scroll-bar")))")
        #expect(nearRect(try rect(rt, "arrow-start"), [0.0, 83.0, 17.0, 17.0]), "left arrow at x=0")
        #expect(nearRect(try rect(rt, "arrow-end"), [183.0, 83.0, 17.0, 17.0]), "right arrow at x=183")
        let ht = try info(rt, "thumb")
        #expect(near(ht.rect[0], 17.0) && near(ht.rect[1], 88.5) && near(ht.rect[3], 6.0) && ht.radius == 2.0, "\(ht.rect) r=\(ht.radius)")

        // Clicking right arrow steps horizontally by 40 pt.
        rt.pointerMove(to: Vec2(191.0, 91.0), at: now)
        rt.pointerDown(at: Vec2(191.0, 91.0), at: now)
        frames(rt, 1, now: &now)
        rt.pointerUp(at: Vec2(191.0, 91.0), at: now)
        frames(rt, 2, now: &now)
        #expect(try rect(rt, "wide")[0] == -step)

        // Plain horizontal track click pages by 90% of viewport width (180 pt).
        rt.pointerMove(to: Vec2(160.0, 91.0), at: now)
        rt.pointerDown(at: Vec2(160.0, 91.0), at: now)
        frames(rt, 1, now: &now)
        rt.pointerUp(at: Vec2(160.0, 91.0), at: now)
        frames(rt, 2, now: &now)
        #expect(try rect(rt, "wide")[0] == -(step + 180.0))

        // Shift+click near the right end jumps straight there.
        let shift = Mods(shift: true)
        rt.pointerMove(to: Vec2(175.0, 91.0), mods: shift, at: now)
        rt.pointerDown(at: Vec2(175.0, 91.0), mods: shift, at: now)
        frames(rt, 1, now: &now)
        rt.pointerUp(at: Vec2(175.0, 91.0), mods: shift, at: now)
        frames(rt, 2, now: &now)
        #expect(try rect(rt, "wide")[0] == -400.0, "Shift+click jumps to horizontal max")

        // 2. Horizontal RTL: start arrow on right, end arrow on left, thumb starts at right.
        let rtl = Runtime(state: true, viewport: Vec2(200, 100), pixelScale: 1.0, systemDark: true) { rtl, _ in hView(rtl) }
        var rnow = 0.0
        _ = rtl.frame(at: rnow)
        frames(rtl, 2, now: &rnow)
        #expect(nearRect(try rect(rtl, "arrow-start"), [183.0, 83.0, 17.0, 17.0]), "RTL start arrow on right")
        #expect(nearRect(try rect(rtl, "arrow-end"), [0.0, 83.0, 17.0, 17.0]), "RTL end arrow on left")
        let rtThumb = try rect(rtl, "thumb")
        #expect(abs(rtThumb[0] + rtThumb[2] - 183.0) < 0.01, "RTL thumb starts flush with right arrow: \(rtThumb)")
        let x0 = try rect(rtl, "wide")[0]
        // Clicking left (end) arrow scrolls toward horizontal max; thumb moves left.
        rtl.pointerMove(to: Vec2(8.0, 91.0), at: rnow)
        rtl.pointerDown(at: Vec2(8.0, 91.0), at: rnow)
        frames(rtl, 1, now: &rnow)
        rtl.pointerUp(at: Vec2(8.0, 91.0), at: rnow)
        frames(rtl, 2, now: &rnow)
        #expect(try rect(rtl, "thumb")[0] < rtThumb[0], "RTL end arrow moves thumb left")
        #expect(try rect(rtl, "wide")[0] != x0)
        // Clicking right (start) arrow returns to start.
        rtl.pointerMove(to: Vec2(191.0, 91.0), at: rnow)
        rtl.pointerDown(at: Vec2(191.0, 91.0), at: rnow)
        frames(rtl, 1, now: &rnow)
        rtl.pointerUp(at: Vec2(191.0, 91.0), at: rnow)
        frames(rtl, 2, now: &rnow)
        #expect(try rect(rtl, "wide")[0] == x0, "RTL start arrow returns to start")

        // 3. Two-axis scrollXY: 17x17 corner stays clear, arrows do not overlap.
        func xyWin() -> El<Int> {
            let k = Kit.neutral(dark: true)
            let w = KitScrollBarStyle.windows(k)
            return col().size(200.0, 120.0).child(
                col()
                    .key("scroll")
                    .wFull()
                    .h(120.0)
                    .scrollXY()
                    .child(el().key("canvas").size(800.0, 600.0))
                    .scrollBarsXYStyled(vertical: w, horizontal: w.horizontal())
            )
        }
        let xy = Runtime(state: 0, viewport: Vec2(200, 120), pixelScale: 1.0, systemDark: true) { _, _ in xyWin() }
        var xnow = 0.0
        _ = xy.frame(at: xnow)
        frames(xy, 2, now: &xnow)
        #expect(nearRect(try rect(xy, "scroll-bar"), [183.0, 0.0, 17.0, 103.0]), "\(String(describing: try? rect(xy, "scroll-bar")))")
        #expect(nearRect(try rect(xy, "scroll-bar-x"), [0.0, 103.0, 183.0, 17.0]), "\(String(describing: try? rect(xy, "scroll-bar-x")))")
        let vEnd = try findUnder(xy, "scroll-bar", "arrow-end").rect
        let hEnd = try findUnder(xy, "scroll-bar-x", "arrow-end").rect
        #expect(nearRect(vEnd, [183.0, 86.0, 17.0, 17.0]), "vertical end arrow stops above corner: \(vEnd)")
        #expect(nearRect(hEnd, [166.0, 103.0, 17.0, 17.0]), "horizontal end arrow stops left of corner: \(hEnd)")
        #expect(try opacity(xy, "scroll-bar") == 1.0)
        #expect(try opacity(xy, "scroll-bar-x") == 1.0)
    }

    @Test("Windows preset supports symmetric hover widening and vertical RTL (windows_tests.rs)")
    func windowsPresetSupportsSymmetricHoverWideningAndVerticalRtl() throws {
        func view(_ rtl: Bool) -> El<Bool> {
            let k = Kit.neutral(dark: true)
            return col().size(200.0, 100.0).dir(rtl ? .rtl : .ltr).child(
                col()
                    .key("scroll")
                    .wFull()
                    .h(100.0)
                    .scroll(stickBottom: false)
                    .child(col().children((0..<20).map { i in el().key("row\(i)").wFull().h(20.0) }))
                    .scrollBarStyled(KitScrollBarStyle.windows(k).hoverWidth(8.0))
            )
        }

        let rt = Runtime(state: false, viewport: Vec2(200, 100), pixelScale: 1.0, systemDark: true) { rtl, _ in view(rtl) }
        var now = 0.0
        _ = rt.frame(at: now)
        frames(rt, 2, now: &now)
        #expect(try rect(rt, "scroll-bar")[2] == 17.0, "hoverWidth 8 stays inside 17 pt strip")
        var t = try rect(rt, "thumb")
        #expect(near(t[0], 188.5) && near(t[2], 6.0), "centred at rest: \(t)")
        rt.pointerMove(to: Vec2(191.0, 22.0), at: now)
        frames(rt, 30, now: &now)
        t = try rect(rt, "thumb")
        #expect(near(t[0], 187.5) && near(t[2], 8.0), "widens symmetrically from centre: \(t)")

        let rtl = Runtime(state: true, viewport: Vec2(200, 100), pixelScale: 1.0, systemDark: true) { rtl, _ in view(rtl) }
        var rnow = 0.0
        _ = rtl.frame(at: rnow)
        frames(rtl, 2, now: &rnow)
        #expect(nearRect(try rect(rtl, "scroll-bar"), [0.0, 0.0, 17.0, 100.0]))
        #expect(nearRect(try rect(rtl, "arrow-start"), [0.0, 0.0, 17.0, 17.0]))
        #expect(nearRect(try rect(rtl, "arrow-end"), [0.0, 83.0, 17.0, 17.0]))
        t = try rect(rtl, "thumb")
        #expect(near(t[0], 5.5) && near(t[2], 6.0), "\(t)")
    }

    // MARK: - scroll_bar/tests.rs (upstream 5aeff50b6 hunks)

    @Test("A horizontal kit track press pages and jumps with the platform modifier (scroll_bar/tests.rs)")
    func horizontalKitTrackPressPagesAndJumpsWithPlatformModifier() throws {
        func hView() -> El<Int> {
            let k = Kit.neutral(dark: true)
            return col().size(200.0, 100.0).child(
                row()
                    .key("hscroll")
                    .wFull()
                    .h(100.0)
                    .scrollX()
                    .child(el().key("wide").w(800.0).h(100.0))
                    .scrollBarStyled(KitScrollBarStyle.fromKit(k).horizontal())
            )
        }
        func press(jumps: Bool, modifier: Bool, hold: Int) throws -> Float {
            let rt = Runtime(state: 0, viewport: Vec2(200, 100), pixelScale: 1.0, systemDark: true) { _, _ in hView() }
            rt.setSystemScrollBars(.always)
            rt.setSystemScrollerJumps(jumps)
            rt.checkLiveOnly(false)
            var now = 0.0
            _ = rt.frame(at: now)
            frames(rt, 2, now: &now)
            #if os(Windows)
            let mods = Mods(shift: modifier)
            #else
            let mods = Mods(alt: modifier)
            #endif
            rt.pointerMove(to: Vec2(190.0, 94.0), mods: mods, at: now)
            rt.pointerDown(at: Vec2(190.0, 94.0), mods: mods, at: now)
            frames(rt, hold, now: &now)
            rt.pointerUp(at: Vec2(190.0, 94.0), mods: mods, at: now)
            frames(rt, 10, now: &now)
            return try rect(rt, "wide")[0]
        }
        #expect(try press(jumps: false, modifier: false, hold: 1) == -180.0, "a plain horizontal track click pages by 90% of viewport width")
        #expect(try press(jumps: false, modifier: false, hold: 12) == -180.0, "and waits before paging again")
        #expect(try press(jumps: false, modifier: false, hold: 60) == -600.0, "held, it pages on to the horizontal end")
        #expect(try press(jumps: false, modifier: true, hold: 1) == -600.0, "jump-modifier click jumps straight to the spot")
        #expect(try press(jumps: true, modifier: false, hold: 1) == -600.0, "as a plain click does when set to jump")
        #expect(try press(jumps: true, modifier: true, hold: 1) == -180.0, "where jump-modifier click pages")
    }

    @Test("ScrollBarPress.begin pages on either axis with the jump modifier rule (press.rs)")
    func scrollBarPressBeginPagesOnEitherAxis() {
        #expect(ScrollBarPress.begin(pointerAlongTrack: 5, thumbStart: 40, thumbLength: 20, jumpModifier: false, jumpPreference: false) == .pages(toward: -1))
        #expect(ScrollBarPress.begin(pointerAlongTrack: 80, thumbStart: 40, thumbLength: 20, jumpModifier: false, jumpPreference: false) == .pages(toward: 1))
        #expect(ScrollBarPress.begin(pointerAlongTrack: 15, thumbStart: 40, thumbLength: 20, jumpModifier: true, jumpPreference: false) == .thumb(grab: 10))
        #expect(ScrollBarPress.begin(pointerAlongTrack: 15, thumbStart: 40, thumbLength: 20, jumpModifier: false, jumpPreference: true) == .thumb(grab: 10))
        #expect(ScrollBarPress.begin(pointerAlongTrack: 15, thumbStart: 40, thumbLength: 20, jumpModifier: true, jumpPreference: true) == .pages(toward: -1))
        #expect(ScrollBarPress.begin(pointerAlongTrack: 45, thumbStart: 40, thumbLength: 20, jumpModifier: false, jumpPreference: false) == .thumb(grab: 5))
        let k = Kit.neutral(dark: true)
        #expect(KitScrollBarStyle.windows(k).jumpsWithShift)
        #if !os(Windows)
        #expect(!KitScrollBarStyle.fromKit(k).jumpsWithShift)
        #endif
    }
}
