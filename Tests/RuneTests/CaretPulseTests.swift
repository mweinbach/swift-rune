// crates/rune/src/runtime/paint/cycle/caret_shape_tests.rs
import Testing
import RuneMotion
@testable import Rune

@Suite("Incremental pulsing caret paint")
struct CaretPulseTests {
    private let dt = 1.0 / 60

    private func runtime(cached: Bool = false, secondary: Bool = false) -> Runtime<TextEdit> {
        var model = TextEdit("hello there")
        model.focused = true
        if secondary { _ = model.addCaret(2) }
        let rt = Runtime(state: model, viewport: Vec2(220, 60), pixelScale: 1) { _, _ in
            let input: El<TextEdit> = textInput(key: "field", \TextEdit.self)
                .size(200, 40).font(TextStyle(size: 14)).autofocus()
                .caret(Color.srgb(0.24, 0.59, 0.31, 0.81))
                .caretStyle(CaretStyle(width: 2, radius: 1, pulse: 1))
            let wrapped: El<TextEdit> = col().key("cached").size(200, 40).cache().child(input)
            return col().size(220, 60).child(cached ? wrapped : input)
        }
        rt.setSystemCaretBlink((0.5, 0.5))
        rt.dispatchFocus(true, at: 0)
        return rt
    }

    @Test(arguments: [false, true])
    func onlyRecordedCaretsChangeAndScaledCaptureLeavesThemIntact(_ secondary: Bool) throws {
        let fast = runtime(secondary: secondary)
        let ordinary = runtime(secondary: secondary)
        var frame = fast.renderFrame(at: 0)
        _ = ordinary.renderFrame(at: 0)
        let slot = try #require(fast.cyclePaint.caretPulse)
        let indices = slot.rects.map { UInt32($0.0) }
        #expect(indices.count == (secondary ? 2 : 1))
        #expect(fast.cyclePaintInfo().indices == indices)
        let paints = fast.paintCount
        let initial = frame.instances
        _ = try fast.paintAtScale(2).get()
        #expect(fast.cyclePaint.caretPulse?.holds(frame.instances) == true)
        for tick in 1...64 {
            let changed = try fast.loopStep(frame: &frame, dt: dt).get()
            #expect(changed == indices)
            let normal = ordinary.renderFrame(at: fast.currentTime)
            #expect(frame.instances == normal.instances, "Pulse tick \(tick)")
            #expect(fast.caretBlinkMachine.phase == ordinary.caretBlinkMachine.phase)
        }
        #expect(fast.paintCount == paints && frame.instances != initial)
        #expect(fast.cyclePaint.caretPulse?.invalidatedKeep == true)
    }

    @Test func checkedLoopPredictsWithoutConsumingTheBlinkClock() throws {
        let rt = runtime()
        rt.loopCheck = LoopStepCheck()
        var frame = rt.renderFrame(at: 0)
        for _ in 0..<10 {
            let old = rt.caretBlinkMachine
            let result = rt.loopStep(frame: &frame, dt: 0.08)
            #expect(result == .failure(LoopStepRefusal("checked against an ordinary frame")))
            #expect(old == rt.caretBlinkMachine)
            let prediction = try #require(rt.loopCheck?.prediction)
            frame = rt.renderFrame(at: prediction.wall)
            #expect(prediction.instances == frame.instances)
            #expect(rt.loopChecked() == .init(count: 0, worst: 0))
        }
    }

    @Test func changedSlotTimeoutSelectionAndCacheFallBackAtomically() throws {
        let rt = runtime()
        var frame = rt.renderFrame(at: 0)
        let i = try #require(rt.cyclePaint.caretPulse?.rects.first?.0)
        let original = frame.instances
        frame.instances[i].rect.x += 1
        let edited = frame.instances
        let initial = rt.caretBlinkMachine
        let stale = rt.loopStep(frame: &frame, dt: dt)
        #expect(stale == .failure(LoopStepRefusal("a slot moved")))
        #expect(frame.instances == edited && rt.currentTime == 0 && rt.caretBlinkMachine == initial)
        frame.instances = original
        let idle = rt.loopStep(frame: &frame, dt: CaretBlinkMachine.idleTimeoutSeconds)
        #expect(idle == .failure(LoopStepRefusal("motion: a pulsing caret (idle)")))
        #expect(frame.instances == original && rt.currentTime == 0 && rt.caretBlinkMachine == initial)
        rt.update { edit, _ in edit.setSelection(anchor: 0, focus: 3) }
        frame = rt.renderFrame(at: dt)
        #expect(rt.cyclePaint.caretPulse == nil)
        if case .success = rt.loopStep(frame: &frame, dt: dt) { Issue.record("Patched an active range selection") }

        let cached = runtime(cached: true)
        var cachedFrame = cached.renderFrame(at: 0)
        #expect(cached.cyclePaint.caretPulse == nil)
        let declined = cached.loopStep(frame: &cachedFrame, dt: dt)
        #expect(declined == .failure(LoopStepRefusal("motion: a pulsing caret")))
    }

    @Test func browsingCaretPatchesWhileSelectionIsCollapsed() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(200, 60), pixelScale: 2) { _, _ in
            text("hello").key("doc").size(200, 60).selectable().caretBrowsing()
                .caret(.white).caretStyle(CaretStyle(width: 1.5, pulse: 1))
        }
        rt.dispatchFocus(true, at: 0)
        rt.setSystemCaretBlink((0.5, 0.5))
        rt.setTabVisitsControls(true)
        _ = rt.renderFrame(at: 0)
        _ = rt.keyDown(KeyEvent(key: .tab), at: 0.01)
        var frame = rt.renderFrame(at: 0.02)
        let slot = try #require(rt.cyclePaint.caretPulse)
        let i = try #require(slot.rects.first?.0)
        let patched = try rt.loopStep(frame: &frame, dt: dt).get()
        #expect(patched == [UInt32(i)])
        #expect(frame.instances[i].fill == slot.fill(for: rt.caretBlinkMachine.alpha))
        _ = rt.keyDown(KeyEvent(key: .arrowRight, mods: .shift), at: 0.1)
        _ = rt.renderFrame(at: 0.11)
        #expect(rt.cyclePaint.caretPulse == nil)
    }

    @Test func slotRelocationAndOpacityPreserveTheRenderersOrderOfOperations() {
        let target = CaretFingerprint.forInput(node: NodeId(1), edit: TextEdit("test"))
        let base = CaretPulseSlot(node: 5, nodeID: NodeId(1), target: target, started: 0, period: 1,
                                  ink: .white, opacity: 0.8, srgb: true, foldScale: 1,
                                  rects: [(2, SIMD4(1, 2, 3, 4))], invalidatedKeep: false)
        var paint = CyclePaint()
        paint.caretPulse = base
        paint.shiftForDotInsertion(at: 2, count: 5)
        #expect(paint.caretPulse?.rects.first?.0 == 7)
        paint.layerFolded(start: 6, opacity: 0.9)
        #expect(paint.caretPulse?.rects.first?.0 == 6)
        #expect(paint.caretPulse?.fill(for: 0.47) == base.fill(for: 0.47) * 0.9)
        paint.layerFolded(start: 5, opacity: 0.7)
        #expect(paint.caretPulse == nil)
        paint.caretPulse = base
        paint.begin()
        #expect(paint.caretPulse == nil)
    }
}
