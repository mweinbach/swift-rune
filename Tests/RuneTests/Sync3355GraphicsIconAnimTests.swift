// Ports of upstream anomalyco/rune animated SVG icon sampling-rate and playback tests:
// - d2a6e65a9: `crates/rune-text/src/icon/anim/tests.rs` (custom capped rates, DISPLAY_RATE)
//   and `crates/rune/src/runtime/tests/icon_anim_fps.rs` (El::icon_anim_fps wakes).
// - 2ba27b264: `crates/rune-text/src/icon/anim/tests.rs` (controlled playback) and
//   `crates/rune/src/runtime/tests/icon_playback.rs` (El::icon_playback / live_icon_progress).
//
// Swift has no forward-probe frame cache (`SlotEntry::next`), so upstream assertions on cached
// probe rasterization counts are adapted to pixel/state/UV assertions.

import Foundation
import XCTest
@testable import Rune
import RuneMotion

final class Sync3355GraphicsIconAnimTests: XCTestCase {
    // MARK: - Fixtures (`icon/anim/tests.rs`)

    static let fastSpinner = SVGIcon(
        viewBox: 24,
        body: #"<rect x="10" y="2" width="4" height="10" rx="2" fill="currentColor"><animateTransform attributeName="transform" type="rotate" from="0 12 12" to="360 12 12" dur="0.5s" repeatCount="indefinite"/></rect>"#
    )
    static let slowOpacity = SVGIcon(
        viewBox: 24,
        body: #"<rect x="2" y="2" width="20" height="20" fill="currentColor"><animate attributeName="opacity" values="0.50;0.54" dur="10s" repeatCount="1" fill="freeze"/></rect>"#
    )
    static let finiteHold = SVGIcon(
        viewBox: 24,
        body: #"<circle cx="12" cy="12" r="8" fill="currentColor"><animate attributeName="opacity" values="0.2;0.2;1.0" keyTimes="0;0.5;1" dur="0.4s" repeatCount="1" fill="freeze"/></circle>"#
    )
    static let rampIndefinite = SVGIcon(
        viewBox: 24,
        body: #"<rect x="2" y="2" width="20" height="20" fill="currentColor"><animate attributeName="opacity" values="0.1;1.0" dur="0.5s" repeatCount="indefinite"/></rect>"#
    )
    /// `icon_playback.rs` `RAMP_ICON` (finite 0.4 s ramp, frozen at the end).
    static let rampFinite = SVGIcon(
        viewBox: 24,
        body: #"<rect x="2" y="2" width="20" height="20" fill="currentColor"><animate attributeName="opacity" values="0.1;1.0" dur="0.4s" repeatCount="1" fill="freeze"/></rect>"#
    )

    private static func readTile(_ atlas: GlyphAtlas, _ entry: GlyphAtlas.Entry) -> [UInt8] {
        let px = entry.pixelSize.x
        let py = entry.pixelSize.y
        let page = Int(entry.page)
        guard let data = atlas.pageData(page) else { return [] }
        let stride = atlas.atlases[page].width
        var out: [UInt8] = []
        out.reserveCapacity(px * py)
        for row in 0..<py {
            let base = (entry.pixelOrigin.y + row) * stride + entry.pixelOrigin.x
            out.append(contentsOf: data[base..<(base + px)])
        }
        return out
    }

    /// Direct coverage at `t` (`CompiledAnim::render_test`), bypassing the atlas slots.
    private static func directCoverage(_ ts: TextSystem, _ icon: SVGIcon, px: Int, at t: Double) -> [UInt8] {
        _ = ts.iconKind(icon)
        return ts.animatedIcons.renderCoverage(icon, pixelSize: px, at: t)?.coverage ?? []
    }

    private func waitingWake(_ state: SVGIconAnimState, file: StaticString = #filePath, line: UInt = #line) -> Double? {
        if case .waitingUntil(let w) = state { return w }
        XCTFail("expected .waitingUntil, got \(state)", file: file, line: line)
        return nil
    }

    // MARK: - d2a6e65a9 rune-text: configurable sampling rate

    func testCustomCappedRatesPaceWaitingUntilAtConfiguredHz() throws {
        for (hz, label) in [(Float(30), "default-30hz"), (60, "custom-60hz"), (12, "custom-12hz")] {
            let rate = AnimRate.fromFps(hz)
            let step = 1.0 / Double(hz)
            let atlas = GlyphAtlas(width: 256, height: 256)
            let ts = TextSystem(glyphAtlas: atlas)
            let icon = Self.fastSpinner

            let q0 = try XCTUnwrap(ts.animatedIconQuad(icon, pixelSize: 32, rate: rate, at: 0.0, scopeID: 1), label)
            let w1 = try XCTUnwrap(waitingWake(q0.state), label)
            XCTAssertEqual(w1, step, accuracy: 1e-6, "\(label): expected wake at \(step)")
            atlas.rowsUploaded(page: 0, rows: (0, 256))

            // Mid-interval redraw reuses the slot with zero re-rasterization and changed == false.
            let beforeMid = ts.animatedIconRasterizations
            let qMid = try XCTUnwrap(ts.animatedIconQuad(icon, pixelSize: 32, rate: rate, at: step * 0.5, scopeID: 1), label)
            XCTAssertEqual(ts.animatedIconRasterizations, beforeMid, "\(label): mid-step must not rasterize")
            XCTAssertFalse(qMid.changed)
            XCTAssertEqual(qMid.entry.uv, q0.entry.uv)

            // Advancing to w1 flips UV and schedules w1 + step.
            let q1 = try XCTUnwrap(ts.animatedIconQuad(icon, pixelSize: 32, rate: rate, at: w1, scopeID: 1), label)
            XCTAssertTrue(q1.changed)
            XCTAssertNotEqual(q1.entry.uv, q0.entry.uv)
            let w2 = try XCTUnwrap(waitingWake(q1.state), label)
            XCTAssertEqual(w2 - w1, step, accuracy: 1e-6, "\(label): steady step must stay \(step)")
            XCTAssertEqual(Self.readTile(atlas, q1.entry), Self.directCoverage(ts, icon, px: 32, at: w1))
        }
    }

    func testDisplayRateReturnsMovingWithOneRasterPerTickAndSkipsUnchangedCoverage() throws {
        // 1. Fast spinner at DISPLAY_RATE: `.moving` on every tick with exactly 1 raster (zero probes).
        let atlas = GlyphAtlas(width: 256, height: 256)
        let ts = TextSystem(glyphAtlas: atlas)
        let fast = Self.fastSpinner
        let q0 = try XCTUnwrap(ts.animatedIconQuad(fast, pixelSize: 32, rate: .displayRate, at: 0.0, scopeID: 1))
        XCTAssertEqual(q0.state, .moving, "DISPLAY_RATE active motion must return .moving")
        XCTAssertTrue(q0.changed)
        XCTAssertEqual(ts.animatedIconRasterizations, 1, "DISPLAY_RATE must perform 1 raster with zero forward probes")
        atlas.rowsUploaded(page: 0, rows: (0, 256))

        var prevUV = q0.entry.uv
        var flips = 0
        for tick in 1...6 {
            let t = Double(tick) / 120.0
            let before = ts.animatedIconRasterizations
            let q = try XCTUnwrap(ts.animatedIconQuad(fast, pixelSize: 32, rate: .displayRate, at: t, scopeID: 1))
            XCTAssertEqual(q.state, .moving)
            XCTAssertEqual(ts.animatedIconRasterizations - before, 1, "120 Hz tick \(tick) must rasterize exactly once")
            if q.changed {
                XCTAssertNotEqual(q.entry.uv, prevUV)
                prevUV = q.entry.uv
                flips += 1
            }
            XCTAssertEqual(Self.readTile(atlas, q.entry), Self.directCoverage(ts, fast, px: 32, at: t))
            atlas.rowsUploaded(page: 0, rows: (0, 256))
        }
        XCTAssertGreaterThanOrEqual(flips, 4, "fast spinner at 120 Hz should flip UV across distinct ticks")

        // 2. Slow opacity ramp at DISPLAY_RATE: unchanged quantized coverage keeps UV and skips writes.
        let atlasSlow = GlyphAtlas(width: 256, height: 256)
        let tsSlow = TextSystem(glyphAtlas: atlasSlow)
        let slow = Self.slowOpacity
        let sq0 = try XCTUnwrap(tsSlow.animatedIconQuad(slow, pixelSize: 24, rate: .displayRate, at: 0.0, scopeID: 1))
        XCTAssertEqual(sq0.state, .moving)
        XCTAssertTrue(sq0.changed)
        atlasSlow.rowsUploaded(page: 0, rows: (0, 256))
        let pageBefore = atlasSlow.pageData(Int(sq0.entry.page)) ?? []

        let sq1 = try XCTUnwrap(tsSlow.animatedIconQuad(slow, pixelSize: 24, rate: .displayRate, at: 1.0 / 120.0, scopeID: 1))
        XCTAssertEqual(sq1.state, .moving)
        XCTAssertFalse(sq1.changed, "unchanged quantized pixels must skip atlas write and UV flip")
        XCTAssertEqual(sq1.entry.uv, sq0.entry.uv)
        XCTAssertEqual(atlasSlow.pageData(Int(sq0.entry.page)) ?? [], pageBefore, "atlas must stay untouched")

        // In-place path skips writes identically on unchanged coverage.
        let sq2 = try XCTUnwrap(tsSlow.animatedIconQuadInPlace(slow, pixelSize: 24, rate: .displayRate, at: 2.0 / 120.0, scopeID: 1))
        XCTAssertEqual(sq2.state, .moving)
        XCTAssertFalse(sq2.changed)
        XCTAssertEqual(sq2.entry.uv, sq0.entry.uv)
        XCTAssertEqual(atlasSlow.pageData(Int(sq0.entry.page)) ?? [], pageBefore)
    }

    func testDisplayRatePreservesFlatHoldsFinishAndCoexistsWithCappedRateOnSameIcon() throws {
        let atlas = GlyphAtlas(width: 256, height: 256)
        let ts = TextSystem(glyphAtlas: atlas)
        let hold = Self.finiteHold

        let qHold = try XCTUnwrap(ts.animatedIconQuad(hold, pixelSize: 24, rate: .displayRate, at: 0.0, scopeID: 3))
        let w = try XCTUnwrap(waitingWake(qHold.state))
        XCTAssertEqual(w, 0.2, accuracy: 1e-4, "hold must still sleep until 0.2")
        atlas.rowsUploaded(page: 0, rows: (0, 256))

        let qMove = try XCTUnwrap(ts.animatedIconQuad(hold, pixelSize: 24, rate: .displayRate, at: 0.25, scopeID: 3))
        XCTAssertEqual(qMove.state, .moving, "active ramp under DISPLAY_RATE must return .moving")
        atlas.rowsUploaded(page: 0, rows: (0, 256))

        let qDone = try XCTUnwrap(ts.animatedIconQuad(hold, pixelSize: 24, rate: .displayRate, at: 0.45, scopeID: 3))
        XCTAssertEqual(qDone.state, .finished, "completed finite icon must still report .finished")

        // Two instances of the same indefinite icon at 30 Hz and DISPLAY_RATE must not alias slots.
        let fast = Self.fastSpinner
        let q30 = try XCTUnwrap(ts.animatedIconQuad(fast, pixelSize: 24, rate: .iconDefault, at: 0.0, scopeID: 10))
        let qDisp = try XCTUnwrap(ts.animatedIconQuad(fast, pixelSize: 24, rate: .displayRate, at: 0.0, scopeID: 11))
        if case .waitingUntil = q30.state {} else { XCTFail("30 Hz instance stays timer-paced, got \(q30.state)") }
        XCTAssertEqual(qDisp.state, .moving, "DISPLAY_RATE instance must not inherit 30 Hz .waitingUntil")
        XCTAssertNotEqual(q30.entry.uv, qDisp.entry.uv, "distinct rates must own independent slot pairs")
        XCTAssertTrue(ts.iconAnimSlotsReady(fast, pixelSize: 24, rate: .displayRate, scopeID: 11))
        XCTAssertTrue(ts.iconAnimSlotsReady(fast, pixelSize: 24, rate: .iconDefault, scopeID: 10))
        XCTAssertFalse(ts.iconAnimSlotsReady(fast, pixelSize: 24, rate: .fromFps(60), scopeID: 10))
    }

    // MARK: - 2ba27b264 rune-text: application-controlled playback

    func testControlledPlaybackProgressReverseLoopsSeekReducedMotionAndRateComposition() throws {
        let atlas = GlyphAtlas(width: 256, height: 256)
        let ts = TextSystem(glyphAtlas: atlas)
        let ramp = Self.rampIndefinite
        let covStart = Self.directCoverage(ts, ramp, px: 24, at: 0.0)
        let covMid = Self.directCoverage(ts, ramp, px: 24, at: 0.25)
        XCTAssertNotEqual(covStart, covMid, "ramp coverage must change over time")
        let info = try XCTUnwrap(ts.iconAnimClipInfo(ramp))
        XCTAssertEqual(info.duration, 0.5, accuracy: 1e-9)
        XCTAssertTrue(info.isIndefinite)

        // 1. Explicit progress(0.0 / 0.5 / 1.0) stays `.finished` with zero wakes.
        var clock = PlaybackClock()
        let pb0 = AnimPlayback.progress(0.0)
        clock.advance(pb0, duration: 0.5, isIndefinite: true, now: 0.0, reducedMotion: false)
        let q0 = try XCTUnwrap(ts.animatedIconQuad(ramp, pixelSize: 24, rate: .iconDefault, at: 0.0, playback: IconPlaybackInput(playback: pb0, clock: clock), scopeID: 101))
        XCTAssertEqual(q0.state, .finished)
        XCTAssertEqual(Self.readTile(atlas, q0.entry), covStart)

        atlas.rowsUploaded(page: 0, rows: (0, 256))
        let pbHalf = AnimPlayback.progress(0.5)
        clock.advance(pbHalf, duration: 0.5, isIndefinite: true, now: 0.0, reducedMotion: false)
        let qHalf = try XCTUnwrap(ts.animatedIconQuad(ramp, pixelSize: 24, rate: .iconDefault, at: 0.0, playback: IconPlaybackInput(playback: pbHalf, clock: clock), scopeID: 101))
        XCTAssertEqual(qHalf.state, .finished)
        XCTAssertTrue(qHalf.changed, "progress seek must flip atlas slot")
        XCTAssertNotEqual(qHalf.entry.uv, q0.entry.uv)
        XCTAssertEqual(Self.readTile(atlas, qHalf.entry), covMid)

        // progress(1.0) on an indefinite ramp holds u = 1.0 (full opacity) instead of wrapping to 0.1,
        // and is honored under reduced motion.
        atlas.rowsUploaded(page: 0, rows: (0, 256))
        let pbEnd = AnimPlayback.progress(1.0)
        clock.advance(pbEnd, duration: 0.5, isIndefinite: true, now: 0.0, reducedMotion: false)
        let qEnd = try XCTUnwrap(ts.animatedIconQuad(ramp, pixelSize: 24, rate: .iconDefault, at: 0.0, playback: IconPlaybackInput(playback: pbEnd, clock: clock, reducedMotion: true), scopeID: 101))
        XCTAssertEqual(qEnd.state, .finished)
        XCTAssertTrue(qEnd.changed, "progress(1.0) must be honored under reduced motion and differ from 0.5")
        let covEnd = Self.readTile(atlas, qEnd.entry)
        let maxStart = Int(covStart.max() ?? 0)
        let maxEnd = Int(covEnd.max() ?? 0)
        XCTAssertGreaterThan(maxEnd, maxStart * 4, "progress(1.0) must evaluate end opacity 1.0, not wrapped 0.1")

        // 2. Reverse once at 2x speed with capped 30 Hz rate probes backward and finishes at 0.0.
        var revClock = PlaybackClock()
        let revPb = AnimPlayback.play().once().speed(-2.0)
        revClock.advance(revPb, duration: 0.5, isIndefinite: true, now: 1.0, reducedMotion: false)
        let qr0 = try XCTUnwrap(ts.animatedIconQuad(ramp, pixelSize: 24, rate: .iconDefault, at: 1.0, playback: IconPlaybackInput(playback: revPb, clock: revClock), scopeID: 102))
        let rw = try XCTUnwrap(waitingWake(qr0.state))
        XCTAssertEqual(rw, 1.0 + 1.0 / 30.0, accuracy: 1e-4, "expected 30 Hz reverse wake")
        atlas.rowsUploaded(page: 0, rows: (0, 256))
        revClock.advance(revPb, duration: 0.5, isIndefinite: true, now: 1.3, reducedMotion: false)
        let qrDone = try XCTUnwrap(ts.animatedIconQuad(ramp, pixelSize: 24, rate: .iconDefault, at: 1.3, playback: IconPlaybackInput(playback: revPb, clock: revClock), scopeID: 102))
        XCTAssertEqual(qrDone.state, .finished, "2x reverse over 0.5 s clip must finish by +0.3 s")

        // 3. PingPong with DISPLAY_RATE returns `.moving`.
        var ppClock = PlaybackClock()
        let ppPb = AnimPlayback.play().pingPong()
        ppClock.advance(ppPb, duration: 0.5, isIndefinite: true, now: 0.0, reducedMotion: false)
        let qpp0 = try XCTUnwrap(ts.animatedIconQuad(ramp, pixelSize: 24, rate: .displayRate, at: 0.0, playback: IconPlaybackInput(playback: ppPb, clock: ppClock), scopeID: 103))
        XCTAssertEqual(qpp0.state, .moving, "PingPong + DISPLAY_RATE must return .moving")

        // 4. Default AUTO lockstep icon on the same scope never aliases controlled slots.
        let qAuto = try XCTUnwrap(ts.animatedIconQuad(ramp, pixelSize: 24, at: 0.0, scopeID: 101))
        XCTAssertNotEqual(qAuto.entry.uv, qEnd.entry.uv, "AUTO lockstep must not alias controlled instance on same scope")

        // Liveness: paused/seeked is not live; playing is.
        XCTAssertFalse(ts.iconAnimLive(ramp, at: 0.0, playback: IconPlaybackInput(playback: pbHalf, clock: clock)))
        XCTAssertTrue(ts.iconAnimLive(ramp, at: 0.0, playback: IconPlaybackInput(playback: .play())))
        XCTAssertFalse(ts.iconAnimLive(ramp, at: 0.0, playback: IconPlaybackInput(playback: .auto, reducedMotion: true)))
    }

    // MARK: - El API

    func testElIconAnimRateAndPlaybackBuildersStoreCanonicalValues() {
        struct S {}
        let base: El<S> = icon(Self.rampFinite, size: 24)
        XCTAssertEqual(base.iconAnimRateValue, .iconDefault)
        XCTAssertEqual(base.iconPlaybackValue, .auto)
        XCTAssertEqual(base.iconAnimFps(60).iconAnimRateValue, .fromFps(60))
        XCTAssertEqual(base.iconAnimFps(Cycle.DISPLAY_RATE).iconAnimRateValue, .displayRate)
        XCTAssertEqual(base.iconAnimFps(-3).iconAnimRateValue, .displayRate)
        XCTAssertEqual(base.iconAnimFps(60).iconAnimFps(30).iconAnimRateValue, .iconDefault)
        XCTAssertNil(base.iconAnimFps(30).runtimeExtra(IconPlaybackExtrasKey.animRate), "default rate stays zero-cost")
        XCTAssertEqual(base.iconProgress(0.25).iconPlaybackValue, .progress(0.25))
        XCTAssertEqual(base.iconPlayback(.paused()).iconPlaybackValue, .paused())
        XCTAssertNil(base.iconPlayback(.auto).runtimeExtra(IconPlaybackExtrasKey.playback), "AUTO stays zero-cost")
    }

    // MARK: - Runtime (`icon_anim_fps.rs`, `icon_playback.rs`)

    final class Box: @unchecked Sendable {
        var playback: AnimPlayback = .auto
        var fps: Float = AnimRate.defaultIconFps
        var live: Live<Float>? = nil
        var icon: SVGIcon = Sync3355GraphicsIconAnimTests.rampFinite
    }

    private func makeRuntime(_ box: Box, reducedMotion: Bool = false) -> Runtime<Box> {
        Runtime(state: box, viewport: Vec2(64, 64), pixelScale: 1.0, reducedMotion: reducedMotion) { s, _ in
            var ic: El<Box> = icon(s.icon, size: 24).color(.white).iconAnimFps(s.fps).iconPlayback(s.playback)
            if let live = s.live {
                ic = ic.liveIconProgress(live)
            }
            return row().sizeFull().child(ic)
        }
    }

    private func glyphUV(_ frame: RenderFrame) -> SIMD4<Float>? {
        frame.instances.first { $0.params.y == KIND_GLYPH }?.uv
    }

    func testRuntimeIconAnimFpsPacesWakesAndDisplayRateRidesDisplayLink() throws {
        let spin = Box()
        spin.icon = Self.fastSpinner
        spin.fps = 60
        let rt = makeRuntime(spin)
        _ = rt.renderFrame(at: 0.0)
        let due = try XCTUnwrap(rt.nextWakeDeadline(after: 0.0), "60 Hz icon arms a timer wake")
        XCTAssertEqual(due, 1.0 / 60.0, accuracy: 2e-3, "expected 60 Hz wake")
        XCTAssertTrue(rt.animatedIconsShown)

        let disp = Box()
        disp.icon = Self.fastSpinner
        disp.fps = Cycle.DISPLAY_RATE
        let rtDisp = makeRuntime(disp)
        _ = rtDisp.renderFrame(at: 0.0)
        XCTAssertTrue(rtDisp.isAnimating, "DISPLAY_RATE icon rides the display link")
        XCTAssertNotEqual(rtDisp.animSources & AnimSource.iconAnim, 0)
    }

    func testRuntimeIconPlaybackPlayPauseReverseRestartAndLoopModes() throws {
        let box = Box()
        box.playback = .play().once()
        let rt = makeRuntime(box)
        let f0 = rt.renderFrame(at: 0.0)
        let due1 = try XCTUnwrap(rt.nextWakeDeadline(after: 0.0), "playing icon arms timer wake")
        XCTAssertEqual(due1, 1.0 / 30.0, accuracy: 2e-3, "expected 30 Hz wake")
        let uv0 = try XCTUnwrap(glyphUV(f0))

        let fMid = rt.renderFrame(at: 0.1)
        let uvMid = try XCTUnwrap(glyphUV(fMid))
        XCTAssertNotEqual(uvMid, uv0, "playing icon must flip atlas UV")

        // Pause mid-flight: no wakes, pixels held.
        rt.update(at: 0.1) { s, _ in s.playback = .paused() }
        let fPaused = rt.renderFrame(at: 0.1)
        XCTAssertNil(rt.nextWakeDeadline(after: 0.1), "paused icon must not arm timer wake")
        XCTAssertFalse(rt.isAnimating)
        let uvPaused = try XCTUnwrap(glyphUV(fPaused))
        XCTAssertEqual(uvPaused, uvMid, "pausing mid-flight holds the current frame without jumping")
        let fPaused2 = rt.renderFrame(at: 0.5)
        XCTAssertNil(rt.nextWakeDeadline(after: 0.5))
        XCTAssertEqual(try XCTUnwrap(glyphUV(fPaused2)), uvPaused)

        // Reverse from the paused position (~0.1 s) back to 0.0, then sleep.
        rt.update(at: 0.5) { s, _ in s.playback = .play().once().reverse() }
        _ = rt.renderFrame(at: 0.5)
        XCTAssertNotNil(rt.nextWakeDeadline(after: 0.5), "reversing from mid-flight must arm wake")
        _ = rt.renderFrame(at: 0.7)
        XCTAssertNil(rt.nextWakeDeadline(after: 0.7), "reverse once reaching 0.0 must finish and sleep")

        // A new restart token replays without unmounting.
        rt.update(at: 0.7) { s, _ in s.playback = .play().once().restart(1) }
        _ = rt.renderFrame(at: 0.7)
        XCTAssertNotNil(rt.nextWakeDeadline(after: 0.7), "new restart token must replay from 0.0")

        // Finite icon forced into loop at 2x with 60 Hz stays live well past its 0.4 s clip.
        let loopBox = Box()
        loopBox.playback = .play().loopMode(.loop).speed(2.0)
        loopBox.fps = 60
        let lrt = makeRuntime(loopBox)
        _ = lrt.renderFrame(at: 0.0)
        let due = try XCTUnwrap(lrt.nextWakeDeadline(after: 0.0))
        XCTAssertEqual(due, 1.0 / 60.0, accuracy: 2e-3)
        _ = lrt.renderFrame(at: 1.5)
        XCTAssertNotNil(lrt.nextWakeDeadline(after: 1.5), "loop on a finite clip stays live past clip duration")

        // PingPong + DISPLAY_RATE rides the display link.
        let ppBox = Box()
        ppBox.playback = .play().pingPong()
        ppBox.fps = Cycle.DISPLAY_RATE
        let pp = makeRuntime(ppBox)
        _ = pp.renderFrame(at: 0.0)
        XCTAssertTrue(pp.isAnimating, "PingPong + DISPLAY_RATE rides display link")

        // Indefinite spinner constrained to once stops after one 0.5 s cycle.
        let onceBox = Box()
        onceBox.icon = Self.fastSpinner
        onceBox.playback = .play().once()
        let ort = makeRuntime(onceBox)
        _ = ort.renderFrame(at: 0.0)
        XCTAssertNotNil(ort.nextWakeDeadline(after: 0.0), "once on indefinite spinner is active during first cycle")
        _ = ort.renderFrame(at: 0.6)
        XCTAssertNil(ort.nextWakeDeadline(after: 0.6), "once on indefinite spinner must finish and sleep after 0.5 s")
    }

    func testRuntimeReducedMotionPausesPlaySnapsOptInAndHonorsExplicitAndLiveSeeks() throws {
        let box = Box()
        box.playback = .play().once()
        let rt = makeRuntime(box, reducedMotion: true)
        let fRest = rt.renderFrame(at: 0.0)
        XCTAssertNil(rt.nextWakeDeadline(after: 0.0), "reduced motion must arm no timer wake")
        XCTAssertFalse(rt.isAnimating)
        let uvRest = try XCTUnwrap(glyphUV(fRest))

        rt.update(at: 0.0) { s, _ in s.playback = .progress(0.75) }
        let fSeek = rt.renderFrame(at: 0.0)
        XCTAssertNil(rt.nextWakeDeadline(after: 0.0))
        let uvSeek = try XCTUnwrap(glyphUV(fSeek))
        XCTAssertNotEqual(uvSeek, uvRest, "explicit progress seek must render the scrubbed pose under reduced motion")

        rt.update(at: 0.0) { s, _ in s.playback = .seconds(0.2) }
        let fSecs = rt.renderFrame(at: 0.0)
        let uvSecs = try XCTUnwrap(glyphUV(fSecs))
        XCTAssertNotEqual(uvSecs, uvSeek, "explicit seconds seek must render the requested timestamp")

        rt.update(at: 0.0) { s, _ in s.playback = .play().once().snapOnReducedMotion(true) }
        let fSnap = rt.renderFrame(at: 0.0)
        XCTAssertNil(rt.nextWakeDeadline(after: 0.0))
        let uvSnap = try XCTUnwrap(glyphUV(fSnap))
        XCTAssertNotEqual(uvSnap, uvSecs, "snapOnReducedMotion must jump to the target endpoint")

        // Live scrubbing is honored under reduced motion with zero view rebuilds.
        let live = Live<Float>(0.25)
        rt.update(at: 0.0) { s, _ in s.live = live }
        let fLive0 = rt.renderFrame(at: 0.0)
        let uvLive0 = try XCTUnwrap(glyphUV(fLive0))
        let commits = rt.viewCommitCount
        _ = live.set(0.9)
        let fLive1 = rt.renderFrame(at: 0.016)
        XCTAssertEqual(rt.viewCommitCount, commits, "live scrub needs zero rebuilds")
        XCTAssertNotEqual(try XCTUnwrap(glyphUV(fLive1)), uvLive0, "live scrub updates pixels under reduced motion")
    }

    func testRuntimeLiveIconProgressScrubsWithoutViewRebuilds() throws {
        let box = Box()
        let live = Live<Float>(0.0)
        box.live = live
        let rt = makeRuntime(box)
        let f0 = rt.renderFrame(at: 0.0)
        XCTAssertNil(rt.nextWakeDeadline(after: 0.0), "scrubbed icon arms no timer wake")
        XCTAssertFalse(rt.isAnimating, "scrubbed icon rests with no display-link hold")
        let uv0 = try XCTUnwrap(glyphUV(f0))
        let commits0 = rt.viewCommitCount

        _ = live.set(0.5)
        let fHalf = rt.renderFrame(at: 1.0 / 120.0)
        XCTAssertEqual(rt.viewCommitCount, commits0, "live scrub must not rebuild the view")
        let uvHalf = try XCTUnwrap(glyphUV(fHalf))
        XCTAssertNotEqual(uvHalf, uv0, "scrubbing to 0.5 must update the rendered icon quad UV")

        _ = live.set(1.0)
        let fFull = rt.renderFrame(at: 2.0 / 120.0)
        XCTAssertEqual(rt.viewCommitCount, commits0)
        XCTAssertNotEqual(try XCTUnwrap(glyphUV(fFull)), uvHalf, "scrubbing to 1.0 must update the quad again")
        XCTAssertNil(rt.nextWakeDeadline(after: 2.0 / 120.0))
    }
}
