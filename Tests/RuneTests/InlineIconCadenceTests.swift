import RuneMotion
import RuneRef
import Testing
@testable import Rune

@Suite("Inline SVG playback and clock isolation")
struct InlineIconCadenceTests {
    private let spinner = SVGIcon(viewBox: 24, body: #"<rect x="10" y="2" width="4" height="10" rx="2" fill="currentColor"><animateTransform attributeName="transform" type="rotate" from="0 12 12" to="360 12 12" dur="0.5s" repeatCount="indefinite"/></rect>"#)
    private let pulse = SVGIcon(viewBox: 24, body: #"<circle cx="12" cy="12" r="8" fill="currentColor"><animate attributeName="opacity" values="0.2;1.0" dur="1s" repeatCount="1" fill="freeze"/></circle>"#)

    private struct Entry {
        var edit: TextEdit
    }

    private func draw<S>(_ rt: Runtime<S>, at time: Double, native: Bool) {
        if native { _ = rt.renderFrame(at: time) }
        else { _ = rt.frame(at: time) }
    }

    @Test(arguments: [false, true])
    func bareIconsAndBothPillKindsOverrideOrInheritCadence(native: Bool) throws {
        var edit = TextEdit("run ")
        edit.insertPill(id: "build:1", label: "@build")
        let style = TextStyle(size: 14, weight: 400)
        for mode in 0...3 {
            for rate in [Float(30), 60, Cycle.DISPLAY_RATE] {
                let rt = Runtime(state: Entry(edit: edit), viewport: Vec2(220, 40), pixelScale: 1) { _, _ in
                    let label: El<Entry>
                    let glyph = InlineIcon.glyph(spinner).size(16)
                    let chip = PillStyle().icon(spinner).iconAnimFps(rate)
                    switch mode {
                    case 0:
                        label = text("sync status").inlineIcon(at: 0, glyph.animFps(rate)).iconAnimFps(12)
                    case 1:
                        label = text("sync status").inlineIcon(at: 0, glyph).iconAnimFps(rate)
                    case 2:
                        label = text("run @build now").pill(4..<10, chip)
                    default:
                        label = textInput(key: "inp", \Entry.edit).pillStyle { _ in chip }
                    }
                    return el().sizeFull().child(label.font(style).color(.white).size(220, 40))
                }
                draw(rt, at: 0, native: native)
                if rate == Cycle.DISPLAY_RATE {
                    #expect(rt.isAnimating && rt.animSources & AnimSource.iconAnim != 0)
                    #expect(rt.nextWakeDeadline(after: 0) == nil)
                } else {
                    #expect(!rt.isAnimating)
                    let due = try #require(rt.nextWakeDeadline(after: 0))
                    #expect(abs(due - 1 / Double(rate)) < 0.0001)
                }
            }
        }
    }

    @Test func sameNodeSameSVGHasIndependentSlotsAndLoopTicks() throws {
        let rt = Runtime(state: (), viewport: Vec2(220, 40)) { _, _ in
            text("one two").font(TextStyle(size: 14, weight: 400)).sizeFull().color(.white)
                .inlineIcon(at: 0, .glyph(spinner).size(16).animFps(12))
                .inlineIcon(at: 4, .glyph(spinner).size(16).animFps(Cycle.DISPLAY_RATE))
        }
        var frame = rt.renderFrame(at: 0)
        let slots = rt.cyclePaint.iconSlots
        try #require(slots.count == 2)
        let before = slots.map { frame.instances[$0.index].uv }
        #expect(before[0] != before[1])
        rt.textSystem.glyphAtlas.rowsUploaded(page: 0, rows: (0, 256))
        let patched = try rt.loopStep(frame: &frame, dt: 1 / 60).get()
        #expect(patched == [UInt32(slots[1].index)])
        #expect(frame.instances[slots[0].index].uv == before[0])
        #expect(frame.instances[slots[1].index].uv != before[1])
    }

    @Test(arguments: [false, true])
    func perBytePlaybackAndGenerationPruning(native: Bool) {
        let rt = Runtime(state: true, viewport: Vec2(220, 40)) { enabled, _ in
            let label: El<Bool> = text("one two").key("text").color(.white).sizeFull()
            if !enabled { return label }
            return label.inlineIcon(at: 0, .glyph(pulse).playback(.play()))
                .pill(4..<7, PillStyle().icon(pulse).iconProgress(0.25))
                .iconPlayback(.paused())
        }
        draw(rt, at: 0, native: native)
        #expect(rt.iconPlayback.clocks.count == 2)
        #expect(rt.nextWakeDeadline(after: 0) != nil)
        draw(rt, at: 0.1, native: native)
        #expect(rt.iconPlayback.clocks.count == 2)
        rt.update { value, tx in value = false; tx.instant() }
        draw(rt, at: 0.2, native: native)
        #expect(rt.iconPlayback.clocks.isEmpty)
        #expect(rt.nextWakeDeadline(after: 0.2) == nil)
    }
}

extension InlineIconCadenceTests {
    @Test func independentPlayingAndSoughtPillsOnlyPatchRunningSlot() throws {
        let rt = Runtime(state: (), viewport: Vec2(320, 64)) { _, _ in
            text("one two").key("pills").font(TextStyle(size: 14, weight: 400)).color(.white).sizeFull()
                .pill(0..<3, PillStyle().icon(pulse).iconPlayback(.play().once()))
                .pill(4..<7, PillStyle().icon(pulse).iconProgress(0.5))
        }
        var frame = rt.renderFrame(at: 0)
        #expect(!rt.isAnimating)
        let due = try #require(rt.nextWakeDeadline(after: 0))
        let before = frame.instances.map(\.uv)
        let node = try #require(rt.flatNodes.first { $0.key == "pills" })
        let chips = node.el.pillChips
        try #require(chips.count == 2)
        #expect(rt.iconLiveForCache(pulse, nodeId: node.nodeId, inline: InlineIconPlayback(chips[0]), at: 0))
        #expect(!rt.iconLiveForCache(pulse, nodeId: node.nodeId, inline: InlineIconPlayback(chips[1]), at: 0))
        rt.textSystem.glyphAtlas.rowsUploaded(page: 0, rows: (0, 256))
        let patched = try rt.loopStep(frame: &frame, dt: due + 0.001).get()
        #expect(patched.count == 1)
        let changed = frame.instances.indices.filter { before[$0] != frame.instances[$0].uv }
        #expect(changed.map { UInt32($0) } == patched)
    }

    @Test(arguments: [false, true])
    func pausedEditAndReducedMotionSeekStayAsleep(native: Bool) {
        var edit = TextEdit()
        edit.insertPill(id: "tag", label: "a")
        let field = Runtime(state: Entry(edit: edit), viewport: Vec2(240, 64)) { _, _ in
            textInput(key: "input", \Entry.edit).font(TextStyle(size: 14, weight: 400)).sizeFull()
                .pillStyle { _ in PillStyle().icon(spinner).iconPlayback(.paused()) }
        }
        draw(field, at: 0, native: native)
        #expect(!field.isAnimating && field.nextWakeDeadline(after: 0) == nil)
        let seek = Runtime(state: (), viewport: Vec2(240, 64)) { _, _ in
            text("inline").key("inline").font(TextStyle(size: 14, weight: 400)).sizeFull()
                .inlineIcon(at: 0, .glyph(pulse).progress(0.5))
        }
        seek.setSystemReducedMotion(true)
        draw(seek, at: 0, native: native)
        #expect(!seek.isAnimating && seek.nextWakeDeadline(after: 0) == nil)
        #expect(seek.iconPlayback.clocks.count == 1)
    }

    @Test func memoizedIconProgressInvalidatesItsTile() throws {
        let rt = Runtime(state: Float(0), viewport: Vec2(120, 64)) { progress, _ in
            memo("icon-playback-memo", 0) { icon(pulse, size: 24).color(.white) }.iconProgress(progress)
        }
        let before = try #require(rt.renderFrame(at: 0).instances.first { $0.params.y == KIND_GLYPH })
        rt.textSystem.glyphAtlas.rowsUploaded(page: 0, rows: (0, 256))
        rt.update { progress, _ in progress = 1 }
        let after = try #require(rt.renderFrame(at: 0).instances.first { $0.params.y == KIND_GLYPH })
        #expect(!rt.isAnimating && rt.nextWakeDeadline(after: 0) == nil)
        #expect(after.uv != before.uv)
    }
}
