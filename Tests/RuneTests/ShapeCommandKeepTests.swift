// crates/rune/src/runtime/paint/shift/shape_tests.rs
import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("Shifted vector paint")
struct ShapeCommandKeepTests {
    private func paint(_ rt: Runtime<Void>, _ time: Double, at source: SourceLocation = #_sourceLocation) -> RenderFrame {
        // Run the complete input and motion step, including the transition
        // from a settled frame to a moving one, before the comparison paint.
        let frame = rt.renderFrame(at: time)
        guard let output = rt.lastFrameOutput else {
            Issue.record("Missing scene after renderFrame", sourceLocation: source)
            return frame
        }
        let fresh = rt.buildRenderFrame(frameOut: output, now: rt.lastScaledAnimNow, freshRaster: true)
        let bytesMatch = frame.instances.withUnsafeBytes { a in
            fresh.instances.withUnsafeBytes { a.elementsEqual($0) }
        }
        #expect(bytesMatch, "copied vector geometry differs from a fresh emission", sourceLocation: source)
        #expect(frame.marks == fresh.marks, sourceLocation: source)
        #expect(rt.paintKeepMismatches == 0, sourceLocation: source)
        return frame
    }

    private func scroll(_ scale: Float, _ shape: Shape) -> Runtime<Void> {
        let rt = Runtime<Void>(state: (), viewport: Vec2(240, 220), pixelScale: scale) { _, _ in
            col().key("scroll").size(240, 220).scrollY(stickBottom: false)
                .children((0..<20).map { i -> El<Void> in
                    row().key("row-\(i)").wFull().h(36).px(8).child(
                        canvasWith { _, _ in shape }.key("thumb-\(i)").size(24, 24))
                })
        }
        rt.setSystemReducedMotion(false)
        rt.setRendererKind(.gpu)
        rt.setPaintKeepCopies(true)
        return rt
    }

    @Test(arguments: [Float(1), 1.25, 1.5, 2])
    func boxedRectGradientAndTrianglesGlideTogether(scale: Float) {
        let gradient = ShapeGradient.radial(Vec2(12.3, 10.7), radius: 10, [(0, Color.white), (1, .black)])
        let shape = Shape().viewBox(24, 24)
            .rect([2.25, 3.25, 16, 12], color: .white)
            .rectGradient([4, 6, 14, 10], gradient: gradient)
            .fill([[2, 22], [12, 4], [22, 22]], color: .white)
        let rt = scroll(scale, shape)
        let first = paint(rt, 0)
        #expect(first.instances.contains { $0.params.y == KIND_TRIANGLE })
        #expect(first.instances.contains { $0.params.y == KIND_RADIAL })
        var shifted = 0, fractional = false
        for i in 1...12 {
            let time = Double(i) / 160
            rt.wheel(WheelEvent(dx: 0, dy: -0.22), at: Vec2(100, 100), now: time)
            let result = paint(rt, time)
            shifted += rt.paintCommands?.shapes.shifted ?? 0
            fractional = fractional || result.instances.contains {
                $0.params.y == KIND_RADIAL && $0.rect.y.rounded() != $0.rect.y
            }
        }
        #expect(fractional)
        #expect(shifted > 0)
    }

    @Test(arguments: [Float(1), 1.25, 1.5, 2])
    func unboxedSegmentsAndTrianglesKeepAllVertices(scale: Float) {
        let shape = Shape().segment([1.23, 2.34], [19.6, 4.52], width: 1.25, cap: .round, color: .white)
            .fill([[0.5, 4.5], [11.1, 6.6], [14.8, 21.3]], color: .white)
        let rt = scroll(scale, shape)
        _ = paint(rt, 0)
        var shifted = 0
        for i in 1...8 {
            let time = Double(i) / 120
            rt.wheel(WheelEvent(dx: 0, dy: -1.16), at: Vec2(100, 100), now: time)
            let frame = paint(rt, time)
            #expect(frame.instances.contains { $0.params.y == KIND_SEGMENT })
            shifted += rt.paintCommands?.shapes.shifted ?? 0
        }
        #expect(shifted > 0)
    }

    @Test(arguments: [Float(1), 1.5, 2])
    func subQuantumViewBoxHairlineIsNotRoundedAway(scale: Float) {
        let width: Float = 1 / 256
        let rt = scroll(scale, Shape().viewBox(24, 24).rect([0, 0, width, 10], color: .white))
        for i in 0...6 {
            let time = Double(i) / 120
            if i > 0 { rt.wheel(WheelEvent(dx: 0, dy: -0.375), at: Vec2(100, 100), now: time) }
            let frame = paint(rt, time)
            #expect(frame.instances.contains { $0.params.y == KIND_RECT && abs($0.rect.z - width * scale) < 1e-5 })
            #expect(rt.paintCommands?.shapes.shifted == 0)
        }
    }
}
