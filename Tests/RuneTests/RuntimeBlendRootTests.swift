import RuneMotion
import Testing
@testable import Rune

@Suite("Window blend and clear sampling")
struct RuntimeBlendRootTests {
    private let base = Color(r: 0.4, g: 0.2, b: 0.125, a: 0.6)

    @Test func opaqueClearSamplesPresentedRootColor() throws {
        let rt = Runtime(state: base, viewport: Vec2(96, 72)) { fill, _ in
            el().size(96, 72).bg(fill).motion(Spring(duration: 0.25, bounce: 0))
        }
        let start = rt.renderFrame(at: 0)
        #expect(rt.clearColor == base.alpha(1))
        #expect(start.clearColor == base.alpha(1).simd4(srgb: rt.srgbBlend))
        rt.update(at: 0.01) { fill, _ in fill = .white }
        _ = rt.renderFrame(at: 0.01)
        let frame = rt.renderFrame(at: 0.035)
        let showing = try #require(rt.windowRootFill())
        #expect(showing.r > base.r && showing.r < 1)
        #expect(rt.clearColor == showing.alpha(1))
        #expect(frame.clearColor == showing.alpha(1).simd4(srgb: rt.srgbBlend))
    }

    @Test func explicitClearSurvivesImplicitValueAndSurfaceToggles() {
        let rt = Runtime(state: base, viewport: Vec2(96, 72)) { fill, _ in
            el().size(96, 72).bg(fill)
        }
        _ = rt.renderFrame(at: 0)
        let clear = rt.clearColor
        rt.clearColor = clear
        rt.update { fill, tx in fill = .white; tx.instant() }
        _ = rt.renderFrame(at: 0.01)
        #expect(rt.clearColor == clear)
        rt.setTransparent(true)
        #expect(rt.renderFrame(at: 0.02).clearColor == .zero)
        rt.setTransparent(false)
        #expect(rt.clearColor == clear)
        rt.clearColor = base
        let frame = rt.renderFrame(at: 0.03)
        let encoded = base.simd4(srgb: rt.srgbBlend)
        #expect(frame.clearColor == encoded * SIMD4(base.a, base.a, base.a, 1))
    }

    @Test func imageTintFlagsSaturateBeforeMaskedBrightness() {
        let flags: [Float] = [.nan, -.infinity, -1, 1.49, 1.5, 2, 3, 4, .greatestFiniteMagnitude, .infinity]
        for srgb in [true, false] {
            var instances = flags.map {
                RenderInstance(fill: SIMD4(repeating: 1), params: SIMD4(0, KIND_IMAGE, $0, 1))
            }
            applyInstancesBrightness(&instances, from: 0, brightness: 0.5, srgb: srgb)
            let dimmed = srgb ? Float(0.5) : MotionColor.srgbDecode(MotionColor.srgbEncode(1) * 0.5)
            for (index, instance) in instances.enumerated() {
                let tinted = [4, 5, 6, 8, 9].contains(index)
                #expect(instance.fill.x == (tinted ? dimmed : 1))
                #expect(instance.fill.w == 1)
            }
        }
    }

    @Test func flatFillMatchesPremultipliedBaseThenOpacity() {
        let color = Color(r: 1, g: 0.67, b: 0.3, a: 0.72)
        for srgb in [false, true] {
            var expected = premulSIMD4(color, srgb: srgb)
            expected.x = color.a
            #expect(plainFill(color, opacity: 0.84, srgb: srgb) == expected * 0.84)
        }
    }

    @Test func blendChangeRequestsOnlyTheFirstFrame() {
        let rt = Runtime(state: (), viewport: Vec2(96, 72)) { _, _ in el().size(96, 72).bg(.white) }
        _ = rt.renderFrame(at: 0)
        let newMode = !rt.srgbBlend
        let changed = rt.updateIf { _, tx in tx.setSrgbBlend(newMode); return false }
        #expect(changed && rt.srgbBlend == newMode)
        _ = rt.renderFrame(at: 0.01)
        let redundant = rt.updateIf { _, tx in tx.setSrgbBlend(newMode); return false }
        #expect(!redundant && !rt.needsCommit)
    }

    @MainActor
    @Test func fadeStopsReportLastPresentedFrame() {
        let fade = ScrollFade.strength(28).fullAt(20).stops([(0.8, 0.5)]).withEnd(.strength(14).linear())
        let rt = Runtime(state: true, viewport: Vec2(200, 200), pixelScale: 2) { active, _ in
            if !active { return el().size(200, 200).bg(.white) }
            return col().key("scroll").size(200, 200).scrollY().scrollFade(fade)
                .child(el().size(200, 500).shrink(0).bg(.white))
        }
        _ = rt.renderFrame(at: 0)
        rt.update { _, tx in tx.scrollToInstant("scroll", x: 0, y: 10) }
        let first = rt.renderFrame(at: 0.1)
        #expect(rt.fadeStops() == packFadeStops([ScrollFadeStop(0.8, 0.5)]))
        rt.update { active, tx in active = false; tx.instant() }
        #expect(rt.fadeStops() == first.fadeStops)
        let next = rt.renderFrame(at: 0.2)
        #expect(rt.fadeStops() == next.fadeStops)
        #expect(next.fadeStops != first.fadeStops)
    }
}
