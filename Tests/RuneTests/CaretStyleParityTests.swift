import Testing
import RuneMotion
@testable import Rune

@Suite("Custom insertion carets")
@MainActor
struct CaretStyleParityTests {
    @Test("Style bounds and line-height limits are deterministic")
    func sanitizeAndClamp() {
        let wild = CaretStyle(width: .nan, inset: -.infinity, radius: -0.0, pulse: 0)
        #expect(wild.sanitized().isDefault)
        let large = CaretStyle(width: 99, inset: 2000, radius: 90, pulse: 200).sanitized()
        #expect(large == CaretStyle(width: 64, inset: 1024, radius: 64, pulse: 120))
        #expect(CaretStyle().width(-1).pulse(0.01).sanitized() == CaretStyle(width: 0.5, pulse: 0.1))
        let caret = DrawnCaret(line: SIMD4(1, 2, 1.5, 10), originX: 0, scale: Vec2(1, 1),
                               pixelScale: 2, style: large)
        #expect(caret.rect == SIMD4(0, 13.5, 128, 1))
        #expect(caret.radius == 0.5)
    }

    @Test("A pulse interpolates without timer wakes and goes idle after one minute")
    func pulse() {
        let target = CaretFingerprint.forBrowse(node: NodeId(42), byte: 1, affinity: .downstream)
        var machine = CaretBlinkMachine()
        let effects = machine.step(.pulse(target: target, period: 2, now: 5))
        #expect(effects.isEmpty && machine.due() == nil)
        #expect(machine.isPulsing && machine.alpha == 1)
        machine.step(.pulse(target: target, period: 2, now: 6))
        #expect(abs(machine.alpha - 0.15) < 1e-6)
        machine.step(.pulse(target: target, period: 2, now: 6.5))
        #expect(abs(machine.alpha - 0.575) < 1e-6)
        machine.step(.pulse(target: target, period: 2, now: 65))
        #expect(!machine.isPulsing && machine.alpha == 1)
        machine.step(.pulse(target: target, period: 2, now: 66))
        #expect(!machine.isPulsing)
        machine.activity()
        machine.step(.pulse(target: target, period: 2, now: 66))
        #expect(machine.isPulsing)
        #expect(CaretBlinkMachine.pulseAlpha(elapsed: .nan, period: 1) == 1)
        #expect(CaretBlinkMachine.pulseAlpha(elapsed: 0, period: 0) == 1)
    }

    @Test("Reference and instance paint agree on geometry and pulse activity")
    func fieldPainting() throws {
        for metal in [false, true] {
            let color = Color.srgb(0, 1, 0)
            let style = CaretStyle(width: 4, inset: 2, radius: 9, pulse: 1)
            let runtime = Runtime(state: TextEdit("abc"), viewport: Vec2(180, 60), pixelScale: 2) { _, _ in
                textInput(key: "i", \TextEdit.self).size(180, 60).font(TextStyle(size: 16).lh(30))
                    .autofocus(true).caret(color).caretStyle(style)
            }
            runtime.nonactivatingOverlay = true
            runtime.setSystemCaretBlink((0.5, 0.5))
            let ink = color.simd4(srgb: runtime.srgbBlend)
            let drawn: SIMD4<Float>?
            if metal {
                drawn = runtime.renderFrame(at: 0).instances.first(where: { $0.fill == ink })?.rect
            } else {
                drawn = runtime.frame(at: 0).primitives.first(where: { $0.fill == ink })?.rect
            }
            let rect = try #require(drawn)
            let report = try #require(runtime.element(byKey: "i")?.caret)
            #expect(rect.z == 8 && abs(rect.w - 40) < 0.01)
            #expect(report == [rect.x / 2, rect.y / 2, rect.z / 2, rect.w / 2])
            #expect(runtime.caretBlinkMachine.isPulsing)
            #expect(runtime.animSources & AnimSource.caretPulse != 0)
            if metal { _ = runtime.renderFrame(at: 0.5) }
            else { _ = runtime.frame(at: 0.5) }
            #expect(abs(runtime.caretBlinkMachine.alpha - 0.15) < 1e-6)
            if metal { _ = runtime.renderFrame(at: 60) }
            else { _ = runtime.frame(at: 60) }
            #expect(!runtime.caretBlinkMachine.isPulsing)
            #expect(runtime.animSources & AnimSource.caretPulse == 0)
        }
    }

    @Test("Secondary carets are visible through both painters")
    func multipleCarets() {
        var edit = TextEdit("abc", multiline: true)
        let added = edit.addCaret(0)
        #expect(added)
        let color = Color.srgb(0, 1, 0)
        let runtime = Runtime(state: edit, viewport: Vec2(160, 50), pixelScale: 2) { _, _ in
            textInput(key: "i", \TextEdit.self).size(160, 50).autofocus(true)
                .caret(color).caretStyle(CaretStyle(width: 3, radius: 1))
        }
        let ink = color.simd4(srgb: runtime.srgbBlend)
        let primitives = runtime.frame(at: 0).primitives.filter { $0.fill == ink }
        let instances = runtime.renderFrame(at: 0.1).instances.filter { $0.fill == ink }
        #expect(primitives.count == 2)
        #expect(instances.count == 2)
        #expect(primitives.allSatisfy { $0.rect.z == 6 })
        #expect(instances.allSatisfy { $0.rect.z == 6 })
    }
}
