// crates/rune/src/runtime/paint/cycle_quiet_tests.rs
import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("Quiet ordinary frames with text and charts")
struct QuietCaretShapeTests {
    private func fixture(pulse: Bool, shape: ShapeRevision) -> Runtime<TextEdit> {
        var edit = TextEdit("draft")
        edit.focused = true
        let rt = Runtime(state: edit, viewport: Vec2(260, 140), pixelScale: 1) { _, _ in
            var input: El<TextEdit> = textInput(key: "field", \TextEdit.self)
                .size(200, 36).font(TextStyle(size: 14)).autofocus().caret(.white).caretBlink(true)
            if pulse { input = input.caretStyle(CaretStyle(width: 2, radius: 1, pulse: 1)) }
            let cycle = Cycle(period: 1, stops: [(0, 0.2), (0.5, 1), (1, 0.2)], fps: Cycle.DISPLAY_RATE)
            let spinner: El<TextEdit> = el().key("dot").size(16, 16).bg(.white).a11yHidden().cycle(cycle)
            let chart: El<TextEdit> = el().key("chart").size(200, 40).shapeWithRev(shape) { _, _, spare in
                let r = Float(shape.get())
                var next = spare.rect([0, 4, 16 + r * 4, 32], color: .white)
                    .rect([48, 8, 12 + r * 3, 28], color: .black)
                if r >= 3 { next = next.rect([96, 6, 10, 30], color: .white) }
                return next
            }
            return col().size(260, 140).child(spinner).child(input).child(chart)
        }
        rt.setSystemReducedMotion(false)
        rt.setSystemCaretBlink((0.5, 0.5))
        rt.dispatchFocus(true, at: 0)
        return rt
    }

    private func frame(_ runtime: Runtime<TextEdit>, at time: Double) -> RenderFrame {
        runtime.withPassiveShapeMode(.live) { runtime.renderFrame(at: time) }
    }

    @Test func futureHardBlinkPreservesQuietSlotUntilDue() throws {
        let fast = fixture(pulse: false, shape: ShapeRevision())
        _ = frame(fast, at: 0)
        let initial = fast.paintCount
        let deadline = try #require(fast.caretBlinkWakeDeadline())
        for i in 1...5 {
            _ = frame(fast, at: Double(i) / 60)
            #expect(fast.paintCount == initial)
            #expect(fast.caretBlinkWakeDeadline() == deadline)
        }
        #expect(fast.quietLoopPatches >= 5)
        _ = frame(fast, at: deadline)
        #expect(fast.paintCount > initial)
    }

    @Test func loopPulseAndFixedArityShapesPatchTogether() throws {
        let revision = ShapeRevision()
        let fast = fixture(pulse: true, shape: revision)
        let full = fixture(pulse: true, shape: revision)
        _ = frame(fast, at: 0)
        _ = frame(full, at: 0)
        let paint = fast.paintCount
        var serial = fast.cyclePaint.serial
        try #require(fast.cyclePaint.caretPulse != nil)
        for i in 1...6 {
            if i.isMultiple(of: 2) { revision.bump() }
            let time = Double(i) / 60
            full.idlePaint.invalidate()
            let expected = frame(full, at: time)
            let actual = frame(fast, at: time)
            let same = actual.instances.withUnsafeBytes { lhs in
                expected.instances.withUnsafeBytes { rhs in lhs.elementsEqual(rhs) }
            }
            #expect(same)
            #expect(actual.marks == expected.marks)
            #expect(fast.animSources == full.animSources)
            if i < 6 {
                #expect(fast.paintCount == paint)
                #expect((fast.cyclePaint.serial != serial) == i.isMultiple(of: 2))
                serial = fast.cyclePaint.serial
            } else {
                // The added chart bar changes the display-list length.
                #expect(fast.paintCount > paint)
            }
        }
    }
}
