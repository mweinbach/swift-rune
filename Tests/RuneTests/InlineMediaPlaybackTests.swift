import Foundation
import Testing
import RuneRef
@testable import Rune

@Suite("Inline image clocks and reveal opacity")
@MainActor
struct InlineMediaPlaybackTests {
    @Test(arguments: [false, true], [false, true])
    func inlineAnimationUsesTheSharedClockOnlyWhenVisible(reference: Bool, thumbnail: Bool) throws {
        let red: [UInt8] = [255, 0, 0, 255]
        let blue: [UInt8] = [0, 0, 255, 255]
        let frames = [red, blue].map { color in
            AnimatedImageFrame(width: 2, height: 2, rgba: Data(color + color + color + color), durationSeconds: 0.125)
        }
        let pixels = Pixels()
        pixels.setDecoded(DecodedImage(id: "inline", width: 2, height: 2, mips: [], frames: frames, loopCount: 0))
        let rt = Runtime(state: Float.zero, viewport: Vec2(240, 64), pixelScale: 1) { x, _ in
            var label: El<Float> = text("a @logo here").key("value").size(200, 38)
            if thumbnail { label = label.pillWithImage(2..<7, .default, pixels) }
            else {
                label = label.inlineImage(2..<7, .init(pixels: pixels, width: 18, ascent: 12, descent: 4))
            }
            return el().sizeFull().clip().child(label.absolute(x: x, y: 0))
        }
        func sample(_ at: Double) throws -> [UInt8]? {
            if reference {
                let scene = rt.frame(at: at)
                guard let image = scene.primitives.first(where: { $0.kind == .image }) else { return nil }
                let frame = try RuneRef.render(scene)
                let p = frame.pixel(x: Int(image.rect.x + image.rect.z / 2), y: Int(image.rect.y + image.rect.w / 2))
                return [p.x, p.y, p.z, p.w]
            }
            let frame = rt.renderFrame(at: at)
            guard let image = frame.instances.first(where: { $0.params.y == KIND_IMAGE }) else { return nil }
            let byte = (Int(image.uv.y) * frame.images.width + Int(image.uv.x)) * 4
            return Array(frame.images.texels[byte..<(byte + 4)])
        }
        #expect(try sample(30) == red)
        #expect(rt.nextWakeDeadline(after: 30) == 30.125)
        #expect(try sample(30.125) == blue)
        #expect(rt.nextWakeDeadline(after: 30.125) == 30.25)
        #expect(try sample(30.25) == red)
        rt.update(at: 30.26) { offset, tx in offset = -40; tx.settle() }
        _ = try sample(30.27)
        #expect(rt.nextWakeDeadline(after: 30.27) == nil)
        rt.update(at: 30.5) { offset, tx in offset = 0; tx.settle() }
        #expect(try sample(30.5) == red)
        #expect(rt.nextWakeDeadline(after: 30.5) == 30.625)
        rt.setAnimatedImagesPaused(true)
        #expect(try sample(50) == red)
        #expect(rt.nextWakeDeadline(after: 50) == nil)
    }

    @Test(arguments: [true, false])
    func colorIconAndItsRingShareTheWordRamp(reference: Bool) throws {
        let mark = SVGIcon(body: "<path d=\"M0 0H24V24H0Z\" fill=\"#ee8844\"/>")
        let bg = Color(r: 0.4, g: 0.1, b: 0.8, a: 1)
        let rt = Runtime(state: "intro ", viewport: Vec2(260, 80), pixelScale: 2) { value, _ in
            var label: El<String> = text(value).w(250).reveal(0.3)
            if value.count > 6 {
                label = label.pill(6..<12, PillStyle.default.icon(mark).bg(bg).ring(.white))
            }
            return label
        }
        func alphas(_ at: Double) -> (icon: Float, ring: Float, fill: Float) {
            if reference {
                let scene = rt.frame(at: at)
                let icon = scene.primitives.first { $0.kind == .image }
                let ring = scene.primitives.first { $0.border.w > 0 }
                return (icon?.fill.w ?? 0, ring?.border.w ?? 0, ring?.fill.w ?? 0)
            }
            let frame = rt.renderFrame(at: at)
            let icon = frame.instances.first { $0.params.y == KIND_IMAGE }
            let ring = frame.instances.first { $0.params.y == KIND_RECT && $0.border.w > 0 }
            return (icon?.fill.w ?? 0, ring?.border.w ?? 0, ring?.fill.w ?? 0)
        }
        _ = alphas(0)
        for i in 1...40 { _ = alphas(Double(i) / 120) }
        rt.update(at: 40 / 120) { value, _ in value += "@photo" }
        #expect(alphas(40 / 120).icon == 0)
        let partial = alphas(50 / 120)
        #expect(partial.icon > 0.01 && partial.icon < 0.99)
        #expect(abs(partial.fill - partial.icon) < 0.01)
        #expect(abs(partial.ring - partial.icon) < 0.01)
        #expect(alphas(1).icon == 1)
    }
}
