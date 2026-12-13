import RuneMotion
import RuneRef
import Testing
@testable import Rune

@Suite("SVG icon cadence in elements and inline text")
struct IconCadenceTests {
    private let spinner = SVGIcon(viewBox: 24, body: #"<rect x="10" y="2" width="4" height="10" rx="2" fill="currentColor"><animateTransform attributeName="transform" type="rotate" from="0 12 12" to="360 12 12" dur="0.5s" repeatCount="indefinite"/></rect>"#)
    private let slow = SVGIcon(viewBox: 24, body: #"<rect x="2" y="2" width="20" height="20" fill="currentColor"><animate attributeName="opacity" values="0.50;0.54" dur="10s" repeatCount="1" fill="freeze"/></rect>"#)
    private let hold = SVGIcon(viewBox: 24, body: #"<circle cx="12" cy="12" r="8" fill="currentColor"><animate attributeName="opacity" values="0.2;0.2;1.0" keyTimes="0;0.5;1" dur="0.4s" repeatCount="1" fill="freeze"/></circle>"#)

    private func sample(_ source: SVGIcon, fps: Float? = nil) -> Runtime<Void> {
        Runtime(state: (), viewport: Vec2(64, 64)) { _, _ in
            var item: El<Void> = icon(source, size: 24).key("svg").color(.white)
            if let fps { item = item.iconAnimFps(fps) }
            return row().sizeFull().child(item)
        }
    }

    private func slots(_ frame: RenderFrame) -> [Int] {
        frame.instances.indices.filter { frame.instances[$0].params.y == KIND_GLYPH }
    }

    @Test func cappedIconsPatchOneSlotWithoutRebuilding() throws {
        for rate: Float? in [nil, 60, 12] {
            let rt = sample(spinner, fps: rate)
            var frame = rt.renderFrame(at: 0)
            let paints = rt.paintCount
            let step = 1 / Double(rate ?? 30)
            let due = try #require(rt.nextWakeDeadline(after: 0))
            #expect(abs(due - step) < 0.0001)
            #expect(rt.animSources & AnimSource.iconAnim == 0 && !rt.isAnimating)
            let slot = try #require(slots(frame).first)
            let uv = frame.instances[slot].uv
            rt.textSystem.glyphAtlas.rowsUploaded(page: 0, rows: (0, 256))
            let patched = try rt.loopStep(frame: &frame, dt: due + 0.0005).get()
            #expect(patched == [UInt32(slot)])
            #expect(uv != frame.instances[slot].uv)
            #expect(rt.paintCount == paints)
        }
    }

    @Test func displayUpdatesSleepOnHoldFinishAndReduction() throws {
        let rt = sample(spinner, fps: Cycle.DISPLAY_RATE)
        var frame = rt.renderFrame(at: 0)
        let paints = rt.paintCount
        let slot = try #require(slots(frame).first)
        #expect(rt.isAnimating && rt.animSources & AnimSource.iconAnim != 0)
        #expect(rt.nextWakeDeadline(after: 0) == nil)
        var flips = 0
        for _ in 1...12 {
            rt.textSystem.glyphAtlas.rowsUploaded(page: 0, rows: (0, 256))
            let before = frame.instances[slot].uv
            let patched = try rt.loopStep(frame: &frame, dt: 1 / 120).get()
            if !patched.isEmpty {
                #expect(patched == [UInt32(slot)])
                #expect(frame.instances[slot].uv != before)
                flips += 1
            }
        }
        #expect(flips >= 4 && rt.paintCount == paints)
        rt.setSystemReducedMotion(true)
        _ = rt.renderFrame(at: 0.1)
        #expect(!rt.isAnimating && rt.nextWakeDeadline(after: 0.1) == nil)

        let still = sample(slow, fps: Cycle.DISPLAY_RATE)
        var unchanged = still.renderFrame(at: 0)
        let original = unchanged.instances
        still.textSystem.glyphAtlas.rowsUploaded(page: 0, rows: (0, 256))
        let skip = try still.loopStep(frame: &unchanged, dt: 1 / 120).get()
        #expect(skip.isEmpty && original == unchanged.instances)

        let finite = sample(hold, fps: Cycle.DISPLAY_RATE)
        var held = finite.renderFrame(at: 0)
        let until = try #require(finite.nextWakeDeadline(after: 0))
        #expect(!finite.isAnimating && abs(until - 0.2) < 0.001)
        finite.textSystem.glyphAtlas.rowsUploaded(page: 0, rows: (0, 256))
        _ = try finite.loopStep(frame: &held, dt: 0.21).get()
        #expect(finite.isAnimating && finite.animSources & AnimSource.iconAnim != 0)
        for _ in 1...30 where finite.isAnimating {
            finite.textSystem.glyphAtlas.rowsUploaded(page: 0, rows: (0, 256))
            _ = try finite.loopStep(frame: &held, dt: 1 / 120).get()
        }
        #expect(!finite.isAnimating && finite.animSources & AnimSource.iconAnim == 0)
        #expect(finite.nextWakeDeadline(after: finite.currentTime) == nil)
    }

    @Test func memoAndMixedRatesUseDistinctSlots() throws {
        let rt = Runtime(state: Float(30), viewport: Vec2(64, 64)) { fps, _ in
            memo("anim-fps-memo", 0) { icon(spinner, size: 24).color(.white) }.iconAnimFps(fps)
        }
        _ = rt.renderFrame(at: 0)
        #expect(!rt.isAnimating)
        rt.update { rate, _ in rate = Cycle.DISPLAY_RATE }
        _ = rt.renderFrame(at: 0)
        #expect(rt.isAnimating)
        let mixed = Runtime(state: (), viewport: Vec2(120, 40)) { _, _ in
            row().sizeFull().gap(8)
                .child(icon(spinner, size: 24).key("slow").color(.white).iconAnimFps(12))
                .child(icon(spinner, size: 24).key("fast").color(.white).iconAnimFps(Cycle.DISPLAY_RATE))
        }
        var frame = mixed.renderFrame(at: 0)
        let glyphs = slots(frame)
        try #require(glyphs.count == 2)
        let before = glyphs.map { frame.instances[$0].uv }
        #expect(before[0] != before[1])
        mixed.textSystem.glyphAtlas.rowsUploaded(page: 0, rows: (0, 256))
        let patched = try mixed.loopStep(frame: &frame, dt: 1 / 60).get()
        #expect(patched == [UInt32(glyphs[1])])
        #expect(frame.instances[glyphs[0]].uv == before[0])
        #expect(frame.instances[glyphs[1]].uv != before[1])
    }
}
