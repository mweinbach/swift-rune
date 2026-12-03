import Foundation
import Testing
@testable import RuneKit
@testable import Rune
@testable import RuneMotion

/// Ports `crates/rune-kit/src/scroll_bar/pitch_tests.rs` (upstream b4356d3d7
/// `ScrollBarStyle::row_pitch`, plus the 7f5c0a184 `track_offset` page-step fix).
@MainActor
@Suite("Sync3355 Kit ScrollBar Pitch Tests")
struct Sync3355KitScrollBarPitchTests {

    // MARK: - Helpers

    private struct ListSpec: Sendable {
        var viewportH: Float
        var contentH: Float
        var pitch: Float
        var topOffset: Float
        var thumbOnly: Bool
    }

    private nonisolated static func verticalListView(_ spec: ListSpec) -> El<Int> {
        let k = Kit.neutral(dark: true)
        let base = spec.thumbOnly ? KitScrollBarStyle.scrollView(k) : KitScrollBarStyle.fromKit(k)
        let style = base.alwaysVisible().trackOffset(top: spec.topOffset, end: 0.0).rowPitch(spec.pitch)
        return col().size(200.0, spec.viewportH).child(
            col()
                .key("scroll")
                .wFull()
                .h(spec.viewportH)
                .scroll(stickBottom: false)
                .child(el().key("content").wFull().h(spec.contentH))
                .scrollBarStyled(style)
        )
    }

    private func makeList(_ spec: ListSpec, width: Float = 200.0) -> Runtime<Int> {
        Runtime(state: 0, viewport: Vec2(width, spec.viewportH), pixelScale: 1.0, systemDark: true) { _, _ in
            Self.verticalListView(spec)
        }
    }

    private func info<S>(_ rt: Runtime<S>, _ key: String) throws -> ElementInfo {
        try #require(rt.elements().first { !$0.exiting && $0.key == key }, "Missing element \(key)")
    }

    private func rect<S>(_ rt: Runtime<S>, _ key: String) throws -> [Float] {
        try info(rt, key).rect
    }

    private func offsetY<S>(_ rt: Runtime<S>) throws -> Float {
        -(try rect(rt, "content")[1])
    }

    private func offsetX<S>(_ rt: Runtime<S>) throws -> Float {
        -(try rect(rt, "content")[0])
    }

    private func frames<S>(_ rt: Runtime<S>, _ n: Int, now: inout Double) {
        for _ in 0..<n {
            frame(rt, 1.0 / 60.0, now: &now)
        }
    }

    /// `rt.frame(dt)`: advances the clock by `dt` and draws a frame.
    private func frame<S>(_ rt: Runtime<S>, _ dt: Double, now: inout Double) {
        now += dt
        _ = rt.frame(at: now)
    }

    private func start<S>(_ rt: Runtime<S>, now: inout Double) {
        _ = rt.frame(at: now)
        frames(rt, 2, now: &now)
    }

    private func near(_ actual: Float, _ expected: Float, _ eps: Float) -> Bool {
        abs(actual - expected) <= eps
    }

    private func fract(_ v: Float) -> Float {
        v - v.rounded(.towardZero)
    }

    // MARK: - Pure helpers

    @Test("rowPitch builder defaults off, sanitizes invalid values and stays Equatable (pitch_tests.rs)")
    func rowPitchBuilderDefaultsOffSanitizesInvalidValuesAndStaysEquatable() {
        let k = Kit.neutral(dark: true)
        for style in [
            KitScrollBarStyle.fromKit(k),
            KitScrollBarStyle.scrollView(k),
            KitScrollBarStyle.native(thumb: k.c.borderMuted, thumbHover: k.c.borderStrong),
            KitScrollBarStyle.menuScroll(thumb: k.c.borderMuted, thumbHover: k.c.borderStrong),
            KitScrollBarStyle.windows(k),
        ] {
            #expect(style.rowPitch == 0.0, "steering is opt-in across all presets")
        }

        let base = KitScrollBarStyle.fromKit(k)
        let pitched = base.rowPitch(276.0)
        #expect(pitched.rowPitch == 276.0)
        #expect(pitched != base)
        #expect(pitched.rowPitch(0.0) == base, "0.0 disables steering")
        #expect(base.rowPitch(-10.0) == base, "negative pitch disables steering")
        #expect(base.rowPitch(Float.nan) == base, "NaN normalizes to 0.0 and preserves Equatable")
        #expect(base.rowPitch(Float.infinity) == base, "+inf disables steering")
        #expect(base.rowPitch(-Float.infinity) == base, "-inf disables steering")
    }

    @Test("steerDrag keeps every continuous step a quarter row forward across aliasing regimes (pitch_tests.rs)")
    func steerDragKeepsEveryContinuousStepAQuarterRowForward() {
        // Regimes reported in #3118 (0.97, 1.46, 3.04 rows/px) plus exact integer aliasing (1.0, 2.0).
        let cases: [(String, Float, Float)] = [
            ("3-col grid 0.97 rows/px", 276.0, 0.97),
            ("2-col grid 1.46 rows/px", 276.0, 1.46),
            ("details list 3.04 rows/px", 24.0, 3.04),
            ("exact 1.00 row/px alias", 100.0, 1.00),
            ("exact 2.00 rows/px alias", 100.0, 2.00),
        ]
        for (name, pitch, rowsPerPx) in cases {
            let perPx = pitch * rowsPerPx
            let pixels = 120
            let maxOffset = perPx * Float(pixels)

            // Drag forward (0 -> max), 1 px per 16 ms frame.
            var shown: Float = 0.0
            var lastTo: Float = 0.0
            for px in 1...pixels {
                let to = px == pixels ? maxOffset : min(perPx * Float(px), maxOffset)
                let next = ScrollBarMath.steerDrag(shown: shown, to: to, lastTo: lastTo, dt: 1.0 / 60.0, max: maxOffset, pitch: pitch)
                if px == pixels {
                    #expect(next == maxOffset, "\(name): must land exact at max")
                } else {
                    let step = next - shown
                    #expect(step > 0.0, "\(name) px \(px): forward drag moved backwards or stalled (\(step))")
                    if next < maxOffset {
                        let frac = fract(step / pitch)
                        if abs(to - shown) >= 0.5 * pitch {
                            #expect(near(frac, 0.25, 1e-3), "\(name) px \(px) forward quarter-row (\(frac))")
                        } else {
                            #expect(next == to, "\(name) px \(px) under half-pitch lands on to")
                            #expect(frac > 0.0 && frac < 0.5, "\(name) px \(px) linear sub-half step still reads forward (\(frac))")
                        }
                        if rowsPerPx >= 1.0 {
                            #expect(near(frac, 0.25, 1e-3), "\(name) px \(px) >=1 row/px always steers to 0.25 (\(frac))")
                        }
                    }
                    #expect(abs(next - to) <= 0.5 * pitch + 1e-2, "\(name) px \(px): drift \(abs(next - to)) exceeded half a row")
                }
                shown = next
                lastTo = to
            }

            // Drag backward (max -> 0), 1 px per 16 ms frame.
            for px in stride(from: pixels - 1, through: 0, by: -1) {
                let to: Float = px == 0 ? 0.0 : perPx * Float(px)
                let next = ScrollBarMath.steerDrag(shown: shown, to: to, lastTo: lastTo, dt: 1.0 / 60.0, max: maxOffset, pitch: pitch)
                if px == 0 {
                    #expect(next == 0.0, "\(name): must land exact at 0.0")
                } else {
                    let step = shown - next
                    #expect(step > 0.0, "\(name) rev px \(px): upward drag moved forward or stalled (\(step))")
                    if next > 0.0 {
                        let frac = fract(step / pitch)
                        if abs(to - shown) >= 0.5 * pitch {
                            #expect(near(frac, 0.25, 1e-3), "\(name) rev px \(px) quarter-row (\(frac))")
                        } else {
                            #expect(next == to, "\(name) rev px \(px) under half-pitch lands on to")
                            #expect(frac > 0.0 && frac < 0.5, "\(name) rev px \(px) linear sub-half step still reads backward (\(frac))")
                        }
                        if rowsPerPx >= 1.0 {
                            #expect(near(frac, 0.25, 1e-3), "\(name) rev px \(px) >=1 row/px always steers to 0.25 (\(frac))")
                        }
                    }
                    #expect(abs(next - to) <= 0.5 * pitch + 1e-2, "\(name) rev px \(px): drift \(abs(next - to)) exceeded half a row")
                }
                shown = next
                lastTo = to
            }
        }
    }

    @Test("steerDrag nudge preserves raw delta and exact endpoints (pitch_tests.rs)")
    func steerDragNudgePreservesRawDeltaAndExactEndpoints() {
        let pitch: Float = 276.0
        let maxOffset: Float = 100_000.0
        let perPx: Float = 1.46 * pitch // 402.96 pt/px

        // Two continuous steps leave shown behind to by -115.92 pt; a 3rd continuous step would
        // jump +2.25 rows (621 pt) to catch up.
        let s1 = ScrollBarMath.steerDrag(shown: 0.0, to: perPx, lastTo: 0.0, dt: 0.016, max: maxOffset, pitch: pitch)
        #expect(near(s1, 1.25 * pitch, 1e-2), "step 1")
        let s2 = ScrollBarMath.steerDrag(shown: s1, to: 2.0 * perPx, lastTo: perPx, dt: 0.016, max: maxOffset, pitch: pitch)
        #expect(near(s2, 2.5 * pitch, 1e-2), "step 2")

        let catchup = ScrollBarMath.steerDrag(shown: s2, to: 3.0 * perPx, lastTo: 2.0 * perPx, dt: 0.05, max: maxOffset, pitch: pitch)
        #expect(near(catchup - s2, 2.25 * pitch, 1e-2), "continuous step (<100ms) catches up by 2.25 rows")

        let nudge = ScrollBarMath.steerDrag(shown: s2, to: 3.0 * perPx, lastTo: 2.0 * perPx, dt: ScrollBarMetrics.nudgeRest, max: maxOffset, pitch: pitch)
        #expect(near(nudge - s2, perPx, 1e-2), "nudge (>=100ms) moves exact raw 1 px delta")
        #expect(near(nudge - 3.0 * perPx, s2 - 2.0 * perPx, 1e-2), "nudge preserves offset from to")

        // Endpoints stay exact even when nudging after a rest with a positive/negative offset.
        #expect(ScrollBarMath.steerDrag(shown: s1 + 100.0, to: 0.0, lastTo: perPx, dt: 0.25, max: maxOffset, pitch: pitch) == 0.0, "nudge to 0.0 lands exact")
        #expect(ScrollBarMath.steerDrag(shown: maxOffset - perPx - 100.0, to: maxOffset, lastTo: maxOffset - perPx, dt: 0.25, max: maxOffset, pitch: pitch) == maxOffset, "nudge to max lands exact")
    }

    @Test("pageStep snaps above one row and falls back below (pitch_tests.rs)")
    func pageStepSnapsAboveOneRowAndFallsBackBelow() throws {
        #expect(ScrollBarMath.pageStep(visible: 600.0, pitch: 0.0) == nil, "disabled")
        #expect(ScrollBarMath.pageStep(visible: 200.0, pitch: 276.0) == nil, "0.9 * 200 = 180 < 276 falls back to linear")
        #expect(ScrollBarMath.pageStep(visible: 300.0, pitch: 276.0) == nil, "0.9 * 300 = 270 < 276 falls back to linear")
        // 0.9 * 320 = 288 >= 276 -> round(288/276 - 0.25) + 0.25 = round(0.793) + 0.25 = 1.25 * 276
        #expect(near(try #require(ScrollBarMath.pageStep(visible: 320.0, pitch: 276.0)), 1.25 * 276.0, 1e-3), "just over 1 row")
        // 0.9 * 600 = 540 >= 276 -> round(540/276 - 0.25) + 0.25 = round(1.706) + 0.25 = 2.25 * 276
        #expect(near(try #require(ScrollBarMath.pageStep(visible: 600.0, pitch: 276.0)), 2.25 * 276.0, 1e-3), "600 pt viewport")
    }

    // MARK: - Runtime

    @Test("Runtime continuous thumb drag steers both ways and hits exact endpoints (pitch_tests.rs)")
    func runtimeContinuousThumbDragSteersBothWaysAndHitsExactEndpoints() throws {
        // Viewport 400 pt -> track len = 400 - 4 = 396 pt, minThumb = 24 pt -> travel = 372 pt.
        // Choose max so 1 px of thumb travel = 1.46 * 276 = 402.96 pt (exact 2-col grid from #3118).
        let pitch: Float = 276.0
        let perPx: Float = 1.46 * pitch
        let travel: Float = 372.0
        let maxOffset = perPx * travel
        let spec = ListSpec(viewportH: 400.0, contentH: 400.0 + maxOffset, pitch: pitch, topOffset: 0.0, thumbOnly: false)

        let rt = makeList(spec)
        rt.setSystemScrollBars(.always)
        var now = 0.0
        start(rt, now: &now)

        let thumb = try rect(rt, "thumb")
        let x = thumb[0] + thumb[2] * 0.5
        let y0 = thumb[1] + thumb[3] * 0.5
        rt.pointerMove(to: Vec2(x, y0), at: now)
        rt.pointerDown(at: Vec2(x, y0), at: now)
        frame(rt, 1.0 / 60.0, now: &now)

        // Drag down 15 single-pixel steps at 60 Hz.
        var prev = try offsetY(rt)
        #expect(prev == 0.0)
        for px in 1...15 {
            rt.pointerMove(to: Vec2(x, y0 + Float(px)), at: now)
            frame(rt, 1.0 / 60.0, now: &now)
            let cur = try offsetY(rt)
            let step = cur - prev
            #expect(step > 0.0, "down px \(px): must advance forward (got \(step))")
            #expect(near(fract(step / pitch), 0.25, 1e-3), "down px \(px) quarter-row phase (\(step / pitch))")
            #expect(abs(cur - perPx * Float(px)) <= 0.5 * pitch + 0.5, "down px \(px): stayed within half a row of linear target")
            prev = cur
        }

        // Drag all the way past the bottom of the track: must land exact at max.
        rt.pointerMove(to: Vec2(x, y0 + travel + 20.0), at: now)
        frame(rt, 1.0 / 60.0, now: &now)
        #expect(near(try offsetY(rt), maxOffset, 1e-1), "bottom endpoint is exact (\(String(describing: try? offsetY(rt))) vs \(maxOffset))")

        // Drag back up 10 single-pixel steps from the bottom (starting from y0 + travel).
        prev = try offsetY(rt)
        for stepIndex in 1...10 {
            let targetPx = travel - Float(stepIndex)
            rt.pointerMove(to: Vec2(x, y0 + targetPx), at: now)
            frame(rt, 1.0 / 60.0, now: &now)
            let cur = try offsetY(rt)
            let delta = prev - cur
            #expect(delta > 0.0, "up step \(stepIndex): must move upward (got \(delta))")
            #expect(near(fract(delta / pitch), 0.25, 1e-3), "up step \(stepIndex) quarter-row phase (\(delta / pitch))")
            prev = cur
        }

        // Drag all the way to the top: must land exact at 0.0.
        rt.pointerMove(to: Vec2(x, y0 - 20.0), at: now)
        frame(rt, 1.0 / 60.0, now: &now)
        #expect(try offsetY(rt) == 0.0, "top endpoint is exact")
        rt.pointerUp(at: Vec2(x, y0 - 20.0), at: now)
        frame(rt, 1.0 / 60.0, now: &now)
    }

    @Test("Runtime nudge after 100 ms rest preserves raw delta and ignores sideways jitter (pitch_tests.rs)")
    func runtimeNudgeAfterRestPreservesRawDeltaAndIgnoresSidewaysJitter() throws {
        let pitch: Float = 276.0
        let perPx: Float = 1.46 * pitch
        let travel: Float = 372.0
        let maxOffset = perPx * travel
        let spec = ListSpec(viewportH: 400.0, contentH: 400.0 + maxOffset, pitch: pitch, topOffset: 0.0, thumbOnly: false)

        let rt = makeList(spec)
        rt.setSystemScrollBars(.always)
        var now = 0.0
        start(rt, now: &now)

        let thumb = try rect(rt, "thumb")
        let x = thumb[0] + thumb[2] * 0.5
        let y0 = thumb[1] + thumb[3] * 0.5
        rt.pointerMove(to: Vec2(x, y0), at: now)
        rt.pointerDown(at: Vec2(x, y0), at: now)
        frame(rt, 1.0 / 60.0, now: &now)

        // 2 continuous 1 px moves -> shown = 2.5 * pitch = 690.0, raw to = 2 * 402.96 = 805.92.
        rt.pointerMove(to: Vec2(x, y0 + 1.0), at: now)
        frame(rt, 1.0 / 60.0, now: &now)
        rt.pointerMove(to: Vec2(x, y0 + 2.0), at: now)
        frame(rt, 1.0 / 60.0, now: &now)
        let beforeRest = try offsetY(rt)
        #expect(near(beforeRest, 2.5 * pitch, 1e-2), "2 continuous steps land on 2.5 rows (\(beforeRest))")

        // Midway through the rest (60 ms), twitch 1 px sideways (dy = 0): must NOT snap shown and
        // must NOT reset the 100 ms rest timer.
        frame(rt, 0.06, now: &now)
        rt.pointerMove(to: Vec2(x + 1.0, y0 + 2.0), at: now)
        frame(rt, 0.06, now: &now)
        #expect(near(try offsetY(rt), beforeRest, 1e-3), "sideways jitter does not snap offset")

        // Now total time since last scroll-axis move is 120 ms (>= 100 ms): a 1 px nudge moves by
        // exact raw perPx (1.46 rows), NOT the 2.25-row catch-up step!
        rt.pointerMove(to: Vec2(x + 1.0, y0 + 3.0), at: now)
        frame(rt, 1.0 / 60.0, now: &now)
        let afterNudge = try offsetY(rt)
        #expect(near(afterNudge - beforeRest, perPx, 0.2), "1 px nudge after >=100 ms moves exact raw delta (\(afterNudge - beforeRest))")

        // A second nudge after another 120 ms rest also moves exact raw perPx.
        frame(rt, 0.12, now: &now)
        rt.pointerMove(to: Vec2(x + 1.0, y0 + 4.0), at: now)
        frame(rt, 1.0 / 60.0, now: &now)
        let afterSecondNudge = try offsetY(rt)
        #expect(near(afterSecondNudge - afterNudge, perPx, 0.2), "second nudge also moves exact raw delta")

        // Resuming continuous dragging (< 100 ms) steers again to a quarter row.
        rt.pointerMove(to: Vec2(x + 1.0, y0 + 5.0), at: now)
        frame(rt, 1.0 / 60.0, now: &now)
        let resumed = try offsetY(rt)
        #expect(near(fract((resumed - afterSecondNudge) / pitch), 0.25, 1e-3), "resumed drag steers again")

        // Resting >= 100 ms and nudging straight to top lands exact at 0.0.
        frame(rt, 0.15, now: &now)
        rt.pointerMove(to: Vec2(x + 1.0, y0 - 10.0), at: now)
        frame(rt, 1.0 / 60.0, now: &now)
        #expect(try offsetY(rt) == 0.0, "nudge to top lands exact at 0.0")

        rt.pointerUp(at: Vec2(x + 1.0, y0 - 10.0), at: now)
        frame(rt, 1.0 / 60.0, now: &now)
    }

    @Test("Runtime thumb-only ScrollView also steers drags (pitch_tests.rs)")
    func runtimeThumbOnlyScrollViewAlsoSteersDrags() throws {
        // ScrollView preset: inset 8 pt, minThumb 32 pt -> track len = 400 - 16 = 384, travel = 352.
        let pitch: Float = 276.0
        let perPx: Float = 0.97 * pitch // 3-col grid aliasing regime
        let travel: Float = 352.0
        let maxOffset = perPx * travel
        let spec = ListSpec(viewportH: 400.0, contentH: 400.0 + maxOffset, pitch: pitch, topOffset: 0.0, thumbOnly: true)

        let rt = makeList(spec)
        var now = 0.0
        start(rt, now: &now)

        let thumb = try rect(rt, "thumb")
        let x = thumb[0] + thumb[2] * 0.5
        let y0 = thumb[1] + thumb[3] * 0.5
        rt.pointerMove(to: Vec2(x, y0), at: now)
        rt.pointerDown(at: Vec2(x, y0), at: now)
        frame(rt, 1.0 / 60.0, now: &now)

        var prev: Float = 0.0
        for px in 1...8 {
            rt.pointerMove(to: Vec2(x, y0 + Float(px)), at: now)
            frame(rt, 1.0 / 60.0, now: &now)
            let cur = try offsetY(rt)
            let step = cur - prev
            #expect(step > 0.0, "thumbOnly px \(px): forward move")
            #expect(near(fract(step / pitch), 0.25, 1e-3), "thumbOnly px \(px) quarter-row (\(step / pitch))")
            prev = cur
        }
        rt.pointerUp(at: Vec2(x, y0 + 8.0), at: now)
        frame(rt, 1.0 / 60.0, now: &now)
    }

    @Test("Runtime track page steps snap when the viewport fits a row and fall back when smaller (pitch_tests.rs)")
    func runtimeTrackPageStepsSnapWhenViewportFitsRowAndFallBackWhenSmaller() throws {
        let pitch: Float = 276.0

        // 1. Viewport 600 pt -> 0.9 * 600 = 540 >= 276 -> snapped page step = 2.25 * 276 = 621.0.
        let big = ListSpec(viewportH: 600.0, contentH: 10_000.0, pitch: pitch, topOffset: 0.0, thumbOnly: false)
        let rt = makeList(big)
        rt.setSystemScrollBars(.always)
        rt.setSystemScrollerJumps(false)
        var now = 0.0
        start(rt, now: &now)

        let bar = try rect(rt, "scroll-bar")
        let bx = bar[0] + bar[2] * 0.5
        let bottomY = bar[1] + bar[3] - 6.0
        let topY = bar[1] + 6.0

        // Click below thumb: page down by 2.25 * 276 = 621.0.
        rt.pointerMove(to: Vec2(bx, bottomY), at: now)
        rt.pointerDown(at: Vec2(bx, bottomY), at: now)
        frame(rt, 1.0 / 60.0, now: &now)
        #expect(near(try offsetY(rt), 621.0, 1e-2), "first page down snaps to 2.25 * pitch (\(String(describing: try? offsetY(rt))))")

        // Hold past PAGE_DELAY (300 ms) to trigger repeat page: another +621.0 -> 1242.0.
        frame(rt, 0.35, now: &now)
        #expect(near(try offsetY(rt), 1242.0, 1e-2), "held repeat page down snaps to +2.25 * pitch (\(String(describing: try? offsetY(rt))))")
        rt.pointerUp(at: Vec2(bx, bottomY), at: now)
        frame(rt, 1.0 / 60.0, now: &now)

        // Click above thumb: page up by -621.0 -> 621.0.
        rt.pointerMove(to: Vec2(bx, topY), at: now)
        rt.pointerDown(at: Vec2(bx, topY), at: now)
        frame(rt, 1.0 / 60.0, now: &now)
        rt.pointerUp(at: Vec2(bx, topY), at: now)
        frame(rt, 1.0 / 60.0, now: &now)
        #expect(near(try offsetY(rt), 621.0, 1e-2), "page up snaps to -2.25 * pitch (\(String(describing: try? offsetY(rt))))")

        // 2. Viewport 200 pt -> 0.9 * 200 = 180 < 276 -> linear fallback of 180.0.
        let small = ListSpec(viewportH: 200.0, contentH: 10_000.0, pitch: pitch, topOffset: 0.0, thumbOnly: false)
        let rs = makeList(small)
        rs.setSystemScrollBars(.always)
        rs.setSystemScrollerJumps(false)
        var snow = 0.0
        start(rs, now: &snow)
        let sbar = try rect(rs, "scroll-bar")
        let sbx = sbar[0] + sbar[2] * 0.5
        let sBottomY = sbar[1] + sbar[3] - 6.0
        rs.pointerMove(to: Vec2(sbx, sBottomY), at: snow)
        rs.pointerDown(at: Vec2(sbx, sBottomY), at: snow)
        frame(rs, 1.0 / 60.0, now: &snow)
        rs.pointerUp(at: Vec2(sbx, sBottomY), at: snow)
        frame(rs, 1.0 / 60.0, now: &snow)
        #expect(near(try offsetY(rs), 180.0, 1e-2), "when 0.9 * visible < pitch, page falls back to 0.9 * visible (\(String(describing: try? offsetY(rs))))")
    }

    @Test("Runtime short list stays linear with rowPitch enabled (pitch_tests.rs)")
    func runtimeShortListStaysLinearWithRowPitchEnabled() throws {
        // Viewport 400 pt -> track 396 pt. Content 2000 pt -> max = 1600 pt.
        // thumb len = 396 * 400 / 2000 = 79.2 pt -> travel = 316.8 pt -> ~5.05 pt/px << 0.5 * 276 (138 pt).
        let pitch: Float = 276.0
        let spec = ListSpec(viewportH: 400.0, contentH: 2000.0, pitch: pitch, topOffset: 0.0, thumbOnly: false)
        let rt = makeList(spec)
        rt.setSystemScrollBars(.always)
        var now = 0.0
        start(rt, now: &now)

        let thumb = try rect(rt, "thumb")
        let travel = 396.0 - thumb[3]
        let perPx = 1600.0 / travel
        #expect(perPx < 0.5 * pitch, "short list must be under half a row per pixel")

        let x = thumb[0] + thumb[2] * 0.5
        let y0 = thumb[1] + thumb[3] * 0.5
        rt.pointerMove(to: Vec2(x, y0), at: now)
        rt.pointerDown(at: Vec2(x, y0), at: now)
        frame(rt, 1.0 / 60.0, now: &now)

        for px in 1...12 {
            rt.pointerMove(to: Vec2(x, y0 + Float(px)), at: now)
            frame(rt, 1.0 / 60.0, now: &now)
            #expect(near(try offsetY(rt), perPx * Float(px), 1e-2), "short list px \(px) stays linear (\(String(describing: try? offsetY(rt))) vs \(perPx * Float(px)))")
        }
        rt.pointerUp(at: Vec2(x, y0 + 12.0), at: now)
        frame(rt, 1.0 / 60.0, now: &now)
    }

    @Test("Runtime horizontal scroll bar supports rowPitch for drags and pages (pitch_tests.rs)")
    func runtimeHorizontalScrollBarSupportsRowPitchForDragsAndPages() throws {
        func horizView() -> El<Int> {
            let k = Kit.neutral(dark: true)
            let style = KitScrollBarStyle.fromKit(k).horizontal().alwaysVisible().rowPitch(100.0)
            return col().size(400.0, 120.0).child(
                row()
                    .key("hscroll")
                    .wFull()
                    .h(120.0)
                    .scrollX()
                    .child(el().key("content").w(400.0 + 372.0 * 146.0).h(120.0))
                    .scrollBarStyled(style)
            )
        }

        let rt = Runtime(state: 0, viewport: Vec2(400, 120), pixelScale: 1.0, systemDark: true) { _, _ in horizView() }
        rt.setSystemScrollBars(.always)
        rt.setSystemScrollerJumps(false)
        var now = 0.0
        start(rt, now: &now)

        // Page right: 0.9 * 400 = 360 >= 100 -> round(3.6 - 0.25) + 0.25 = 3.25 * 100 = 325.0.
        let bar = try rect(rt, "scroll-bar")
        let by = bar[1] + bar[3] * 0.5
        let rightX = bar[0] + bar[2] - 6.0
        rt.pointerMove(to: Vec2(rightX, by), at: now)
        rt.pointerDown(at: Vec2(rightX, by), at: now)
        frame(rt, 1.0 / 60.0, now: &now)
        rt.pointerUp(at: Vec2(rightX, by), at: now)
        frame(rt, 1.0 / 60.0, now: &now)
        #expect(near(try offsetX(rt), 325.0, 1e-2), "horizontal track page snaps to 3.25 * pitch (\(String(describing: try? offsetX(rt))))")

        // Drag thumb right 3 single-pixel steps: each moves by (k + 0.25) * 100.
        let thumb = try rect(rt, "thumb")
        let x0 = thumb[0] + thumb[2] * 0.5
        let y0 = thumb[1] + thumb[3] * 0.5
        rt.pointerMove(to: Vec2(x0, y0), at: now)
        rt.pointerDown(at: Vec2(x0, y0), at: now)
        frame(rt, 1.0 / 60.0, now: &now)
        var prev = try offsetX(rt)
        for px in 1...3 {
            rt.pointerMove(to: Vec2(x0 + Float(px), y0), at: now)
            frame(rt, 1.0 / 60.0, now: &now)
            let cur = try offsetX(rt)
            let step = cur - prev
            #expect(step > 0.0, "horizontal drag px \(px) moves right")
            #expect(near(fract(step / 100.0), 0.25, 1e-3), "horizontal drag px \(px) quarter-row (\(step / 100.0))")
            prev = cur
        }
        rt.pointerUp(at: Vec2(x0 + 3.0, y0), at: now)
        frame(rt, 1.0 / 60.0, now: &now)
    }

    @Test("Runtime track page excludes trackOffset top in steered and linear paths (pitch_tests.rs, 7f5c0a184)")
    func runtimeTrackPageExcludesTrackOffsetTopInSteeredAndLinearPaths() throws {
        func pages(_ spec: ListSpec, repeatAndUp: Bool) throws -> [Float] {
            let rt = makeList(spec)
            rt.setSystemScrollBars(.always)
            rt.setSystemScrollerJumps(false)
            var now = 0.0
            start(rt, now: &now)
            let bar = try rect(rt, "scroll-bar")
            let bx = bar[0] + bar[2] * 0.5
            let bottomY = bar[1] + bar[3] - 6.0
            let topY = bar[1] + 6.0
            var out: [Float] = []
            rt.pointerMove(to: Vec2(bx, bottomY), at: now)
            rt.pointerDown(at: Vec2(bx, bottomY), at: now)
            frame(rt, 1.0 / 60.0, now: &now)
            out.append(try offsetY(rt))
            if repeatAndUp {
                frame(rt, 0.35, now: &now)
                out.append(try offsetY(rt))
            }
            rt.pointerUp(at: Vec2(bx, bottomY), at: now)
            frame(rt, 1.0 / 60.0, now: &now)
            if repeatAndUp {
                rt.pointerMove(to: Vec2(bx, topY), at: now)
                rt.pointerDown(at: Vec2(bx, topY), at: now)
                frame(rt, 1.0 / 60.0, now: &now)
                rt.pointerUp(at: Vec2(bx, topY), at: now)
                frame(rt, 1.0 / 60.0, now: &now)
                out.append(try offsetY(rt))
            }
            return out
        }

        // Details list from #3202: 200 pt viewport, 24 pt sticky header -> 176 pt of rows in view.
        // 1. With rowPitch(22): 0.9 * 176 = 158.4 -> 7.25 * 22 = 159.5 pt (< 176 pt, zero skipped).
        let steered = try pages(ListSpec(viewportH: 200.0, contentH: 2_000.0, pitch: 22.0, topOffset: 24.0, thumbOnly: false), repeatAndUp: true)
        #expect(near(steered[0], 159.5, 1e-2), "steered page down uses viewport - top (7.25 * 22): \(steered)")
        #expect(near(steered[1], 319.0, 1e-2), "held repeat steered page down uses viewport - top: \(steered)")
        #expect(near(steered[2], 159.5, 1e-2), "steered page up uses viewport - top: \(steered)")

        // 2. Without rowPitch (linear vertical fallback): 0.9 * (200 - 24) = 158.4 pt (< 176 pt).
        let linear = try pages(ListSpec(viewportH: 200.0, contentH: 2_000.0, pitch: 0.0, topOffset: 24.0, thumbOnly: false), repeatAndUp: true)
        #expect(near(linear[0], 158.4, 1e-2), "linear vertical page down uses 0.9 * (viewport - top): \(linear)")
        #expect(near(linear[1], 316.8, 1e-2), "held repeat linear page down uses 0.9 * (viewport - top): \(linear)")
        #expect(near(linear[2], 158.4, 1e-2), "linear vertical page up uses 0.9 * (viewport - top): \(linear)")

        // 3. rowPitch(165): 0.9 * 200 = 180 >= 165, but 0.9 * (200 - 24) = 158.4 < 165, so it must
        // fall back to linear 158.4 pt rather than snapping to 1.25 * 165 = 206.25 pt.
        let threshold = try pages(ListSpec(viewportH: 200.0, contentH: 10_000.0, pitch: 165.0, topOffset: 24.0, thumbOnly: false), repeatAndUp: false)
        #expect(near(threshold[0], 158.4, 1e-2), "pitch threshold compares against 0.9 * (viewport - top): \(threshold)")
    }

    @Test("Runtime horizontal track page excludes trackOffset top in steered and linear paths (pitch_tests.rs, 7f5c0a184)")
    func runtimeHorizontalTrackPageExcludesTrackOffsetTop() throws {
        func horizView(_ pitch: Float) -> El<Float> {
            let k = Kit.neutral(dark: true)
            let style = KitScrollBarStyle.fromKit(k)
                .horizontal()
                .alwaysVisible()
                .trackOffset(top: 24.0, end: 0.0)
                .rowPitch(pitch)
            return col().size(200.0, 120.0).child(
                row()
                    .key("hscroll")
                    .wFull()
                    .h(120.0)
                    .scrollX()
                    .child(el().key("content").w(10_000.0).h(120.0))
                    .scrollBarStyled(style)
            )
        }

        for (pitch, expected, label) in [
            (Float(0.0), Float(158.4), "horizontal linear page uses 0.9 * (viewport - top)"),
            (Float(22.0), Float(159.5), "horizontal steered page uses viewport - top"),
        ] {
            let rt = Runtime(state: pitch, viewport: Vec2(200, 120), pixelScale: 1.0, systemDark: true) { p, _ in horizView(p) }
            rt.setSystemScrollBars(.always)
            rt.setSystemScrollerJumps(false)
            var now = 0.0
            start(rt, now: &now)

            let bar = try rect(rt, "scroll-bar")
            let by = bar[1] + bar[3] * 0.5
            let rightX = bar[0] + bar[2] - 6.0
            rt.pointerMove(to: Vec2(rightX, by), at: now)
            rt.pointerDown(at: Vec2(rightX, by), at: now)
            frame(rt, 1.0 / 60.0, now: &now)
            rt.pointerUp(at: Vec2(rightX, by), at: now)
            frame(rt, 1.0 / 60.0, now: &now)
            #expect(near(try offsetX(rt), expected, 1e-2), "\(label): \(String(describing: try? offsetX(rt)))")
        }
    }
}
