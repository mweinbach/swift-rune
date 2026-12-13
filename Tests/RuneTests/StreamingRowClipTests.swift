import Testing
import RuneMotion
@testable import Rune

@Suite("Nested fades in a growing row")
struct StreamingRowClipTests {
    private func runtime(scale: Float, wheelFade: Bool) -> Runtime<Bool> {
        let result = Runtime(state: false, viewport: Vec2(200, 160), pixelScale: scale) { mounted, _ in
            let font = TextStyle(size: 14, weight: 500)
            var digit: El<Bool> = el().key("wheel").h(20)
                .child(text("1").key("digit").font(font).color(.white))
            if wheelFade { digit = digit.clipFadeLinear(top: 1.5, bottom: 1.5) }
            let command: El<Bool> = row().key("cmd").wFull().h(30).pt(5).gap(4)
                .foldGlide(Spring(duration: 0.26, bounce: 0)).foldFeather(10)
                .child(text("Ran").font(font).color(.white))
                .child(digit)
                .child(text("command").font(font).color(.white))
            let stack: El<Bool> = col().key("rows").wFull().growth().virtualize(30)
                .child(el().key("head").wFull().h(200))
                .children(mounted ? [command] : [])
                .child(el().key("status").wFull().h(24))
            return col().size(200, 160).scrollY(stickBottom: true).child(stack)
        }
        result.setSrgbBlend(true)
        _ = result.renderFrame(at: 0)
        result.update(at: 0) { visible, tx in
            visible = true
            tx.growVisibleTail("rows")
        }
        return result
    }

    @Test(arguments: [Float(1), 2])
    func digitWheelPreservesOuterFeatherDuringFold(_ scale: Float) throws {
        let wheeled = runtime(scale: scale, wheelFade: true)
        let plain = runtime(scale: scale, wheelFade: false)
        #if canImport(Metal) || canImport(CRuneOffscreenGL)
        let gpu = try OffscreenGPURenderer()
        #endif
        var overlap = false
        for step in 1...24 {
            let at = Double(step) / 120
            let masked = wheeled.renderFrame(at: at)
            let reference = plain.renderFrame(at: at)
            let height = try #require(wheeled.element(byKey: "cmd")).rect[3]
            // Five points of top padding put the wheel's lower edge at 25 pt.
            guard (25.1..<27).contains(height) else { continue }
            overlap = true
            var layers = [Float]()
            var glyphCount = 0
            for draw in masked.instances {
                let bottom = unpackFade(draw.fade).width.w
                switch draw.params.y {
                case KIND_LAYER: layers.append(bottom)
                case KIND_LAYER_END: _ = layers.popLast()
                case KIND_GLYPH:
                    glyphCount += 1
                    let feather = layers.reduce(bottom, max)
                    #expect(feather > 3 * scale, "height \(height), glyph fade \(bottom), enclosing fades \(layers)")
                default: break
                }
            }
            #expect(glyphCount > 0)
            #expect(layers.isEmpty)
            #if canImport(Metal) || canImport(CRuneOffscreenGL)
            let actual = try gpu.renderOffscreen(masked)
            let expected = try gpu.renderOffscreen(reference)
            let difference = zip(actual.rgba, expected.rgba).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
            #expect(difference <= 2, "height \(height), max channel drift \(difference)")
            #endif
        }
        #expect(overlap)
        for step in 25..<84 { _ = wheeled.renderFrame(at: Double(step) / 120) }
        let settled = wheeled.renderFrame(at: 84.0 / 120)
        #expect(settled.instances.contains {
            $0.params.y == KIND_GLYPH && abs(unpackFade($0.fade).width.w + 1.5 * scale) < 0.25
        })
    }
}
