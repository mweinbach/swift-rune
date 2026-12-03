import XCTest
@testable import Rune
#if canImport(CRuneGL) && os(macOS)
import CRuneGL
#endif

/// Upstream `render/prewarm.rs` (`d7ca6c5eb`: shutdown order and serialized prewarm tests) and
/// `window/surface/damage.rs` (`c756b5a9e`: present-only damage, whole-frames escape hatch).
final class Sync3355GraphicsRenderWarmDamageTests: XCTestCase {
    // MARK: - d7ca6c5eb

    #if canImport(Metal)
    /// Serializes tests that touch the process-global GPU prewarm slot and leaves it idle on entry
    /// and exit, even after an earlier failure (`prewarm_tests::lock_prewarm_for_test`).
    private static let prewarmLock = NSLock()

    private func withPrewarmLock(_ body: () throws -> Void) rethrows {
        Self.prewarmLock.lock()
        defer {
            WarmGpuCoordinator.shared.shutdownPrewarm(timeout: 5)
            WarmGpuCoordinator.shared.reopenPrewarm()
            Self.prewarmLock.unlock()
        }
        WarmGpuCoordinator.shared.shutdownPrewarm(timeout: 5)
        WarmGpuCoordinator.shared.reopenPrewarm()
        try body()
    }

    func testShutdownGpuDrainsCleanlyWhenIdle() {
        withPrewarmLock {
            XCTAssertEqual(WarmGpuCoordinator.shared.shutdownPrewarm(timeout: 1), .drained, "idle GPU warm-up slot drains immediately")
            XCTAssertTrue(WarmGpuCoordinator.shared.slot.isShutDown)
            WarmGpuCoordinator.shared.reopenPrewarm()
            XCTAssertFalse(WarmGpuCoordinator.shared.slot.isShutDown)
            XCTAssertEqual(WarmGpuCoordinator.shared.slot.state, .idle)
        }
    }

    func testShutdownMarksTheSlotDoneBeforeDroppingWaitingCallbacks() {
        let prepared = PrewarmPrepared()
        let slot = PrewarmSlot(prepared: prepared)
        let ran = NSLock()
        nonisolated(unsafe) var calls = 0
        prepared.add { _ in ran.lock(); calls += 1; ran.unlock() }
        XCTAssertEqual(slot.shutdown(timeout: 1), .drained)
        XCTAssertEqual(slot.state, .done)
        XCTAssertTrue(slot.isShutDown)
        // A start or take racing the shutdown cannot adopt a device: the slot stays done.
        slot.start()
        XCTAssertEqual(slot.state, .done)
        XCTAssertNil(slot.take())
        XCTAssertEqual(slot.state, .done, "take after shutdown does not reopen the slot")
        // The dropped callback never runs, even when a later generation makes a device.
        let gen = prepared.begin()
        prepared.failed(generation: gen)
        Thread.sleep(forTimeInterval: 0.05)
        ran.lock()
        XCTAssertEqual(calls, 0)
        ran.unlock()
        slot.reopen()
        XCTAssertEqual(slot.state, .idle)
        XCTAssertFalse(slot.isShutDown)
        // Reopening an open slot is a no-op.
        slot.reopen()
        XCTAssertEqual(slot.state, .idle)
    }

    func testDiscardAndRestartDoNotReopenAShutDownSlot() {
        let slot = PrewarmSlot()
        slot.shutdown(timeout: 1)
        slot.discard()
        slot.start()
        XCTAssertNotEqual(slot.state, .running)
        XCTAssertTrue(slot.isShutDown)
        slot.reopen()
        XCTAssertFalse(slot.isShutDown)
    }
    #endif

    // MARK: - c756b5a9e

    #if canImport(CRuneGL) && os(macOS)
    func testWholeFramesEnvEscapeHatchDisablesWindowAndOverlayDamage() {
        XCTAssertEqual(rune_parse_whole_frames("1"), 1)
        XCTAssertEqual(rune_parse_whole_frames("0"), 0)
        XCTAssertEqual(rune_parse_whole_frames(""), 0)
        XCTAssertEqual(rune_parse_whole_frames(nil), 0)
        XCTAssertEqual(rune_whole_frames(), ProcessInfo.processInfo.environment["RUNE_WHOLE_FRAMES"] == "1" ? 1 : 0)
    }

    func testOverlayPresentDamageTriggerRequiresLayerAndExtension() {
        XCTAssertEqual(rune_overlay_present_damage_enabled(1, 1, 0), 1)
        XCTAssertEqual(rune_overlay_present_damage_enabled(0, 1, 0), 0)
        XCTAssertEqual(rune_overlay_present_damage_enabled(1, 0, 0), 0)
        XCTAssertEqual(rune_overlay_present_damage_enabled(0, 0, 0), 0)
        XCTAssertEqual(rune_overlay_present_damage_enabled(1, 1, 1), 0)
    }

    private func rect(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ fill: SIMD4<Float>) -> RenderInstance {
        RenderInstance(rect: SIMD4(x, y, w, h), fill: fill, params: SIMD4(0, KIND_RECT, 0, 1), clip: SIMD4(0, 0, 420, 40))
    }

    private func plan(_ d: OpaquePointer, _ frame: [RenderInstance], _ input: RunePresentInput, whole: Bool = false) -> [[Int32]]? {
        var out = [Int32](repeating: 0, count: 16)
        var input = input
        let n = frame.withUnsafeBytes { raw in
            out.withUnsafeMutableBufferPointer { o in
                rune_present_damage_plan(d, raw.baseAddress, frame.count, &input, whole ? 1 : 0, o.baseAddress)
            }
        }
        guard n > 0 else { return nil }
        return (0..<Int(n)).map { Array(out[$0 * 4..<$0 * 4 + 4]) }
    }

    func testPresentDamageTracksIncrementalChangesAndWholeFallbacks() throws {
        XCTAssertEqual(MemoryLayout<RenderInstance>.stride, 128)
        let d = try XCTUnwrap(rune_present_damage_create())
        defer { rune_present_damage_destroy(d) }
        let bg = rect(0, 0, 400, 40, SIMD4(0.1, 0.1, 0.1, 1))
        let dot = rect(8, 12, 8, 8, SIMD4(0.2, 0.9, 0.2, 1))
        let digit1 = rect(200, 10, 12, 16, SIMD4(1, 1, 1, 1))
        let digit2 = rect(200, 10, 12, 16, SIMD4(0.9, 0.5, 0.2, 1))
        let f1 = [bg, dot, digit1]
        let f2 = [bg, dot, digit2]
        var base = RunePresentInput()
        base.width = 400
        base.height = 40
        base.swap = 1
        base.instances_only = 1

        XCTAssertNil(plan(d, f1, base), "the first frame presents whole")
        let rects = try XCTUnwrap(plan(d, f2, base))
        XCTAssertEqual(rects.count, 1)
        let r = rects[0]
        XCTAssertTrue(r[0] <= 200 && r[1] <= 10 && r[2] >= 212 && r[3] >= 26, "digit rect not covered: \(rects)")
        XCTAssertLessThan(r[2] - r[0], 40, "expected a narrow rect, got \(rects)")
        XCTAssertEqual(plan(d, f2, base), [[0, 0, 1, 1]], "nothing changed: one pixel keeps the present narrow")

        // Pixels its instances don't describe present whole and drop the baseline.
        var notOnly = base
        notOnly.instances_only = 0
        XCTAssertNil(plan(d, f1, notOnly))
        XCTAssertNil(plan(d, f1, base))
        XCTAssertNotNil(plan(d, f2, base))

        // A new swap chain, size or fade stops present whole once.
        var swap2 = base
        swap2.swap = 2
        XCTAssertNil(plan(d, f1, swap2))
        XCTAssertNotNil(plan(d, f2, swap2))
        var wider = swap2
        wider.width = 420
        XCTAssertNil(plan(d, f1, wider))
        XCTAssertNil(plan(d, f2, swap2))
        var faded = swap2
        faded.fade_lo = 0.25
        faded.fade_hi = 0.75
        XCTAssertNil(plan(d, f1, faded))
        // -0 and 0 fade stops compare alike.
        var negZero = swap2
        negZero.fade_lo = -0.0
        XCTAssertNil(plan(d, f1, swap2))
        XCTAssertNotNil(plan(d, f2, negZero))

        // Glyph atlas changes over unchanged instances present whole.
        var resets = swap2
        resets.atlas_resets = 1
        XCTAssertNil(plan(d, f1, resets))
        var pending = resets
        pending.atlas_pending_fills = 1
        XCTAssertNil(plan(d, f2, pending), "a glyph refill under unchanged rasterization")
        var dirty = resets
        dirty.atlas_dirty_rows = 1
        XCTAssertEqual(plan(d, f2, resets), [[0, 0, 1, 1]], "the refilled frame is the new baseline")
        XCTAssertNil(plan(d, f2, dirty), "unchanged instances over dirty atlas rows")
        XCTAssertNotNil(plan(d, f1, resets))

        // RUNE_WHOLE_FRAMES presents whole and resets the baseline.
        XCTAssertNil(plan(d, f2, resets, whole: true))
        XCTAssertNil(plan(d, f1, resets))

        // Layers and other non-flat kinds present whole.
        var layer = digit1
        layer.params.y = KIND_LAYER
        XCTAssertNil(plan(d, [bg, layer], resets))
        XCTAssertNil(plan(d, [bg, layer], resets))

        // Reset drops the baseline.
        XCTAssertNil(plan(d, f1, resets))
        rune_present_damage_reset(d)
        XCTAssertNil(plan(d, f1, resets))
        XCTAssertNotNil(plan(d, f2, resets))
    }
    #endif
}
