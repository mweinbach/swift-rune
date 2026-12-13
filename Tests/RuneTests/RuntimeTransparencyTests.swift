import Testing
@testable import Rune
import RuneMotion

@Suite("Runtime surface transparency")
struct RuntimeTransparencyTests {
    private let opaque = Color(r: 0.1, g: 0.2, b: 0.3, a: 1)

    @Test func togglesRestoreTheOpaqueContentImmediatelyAndOnlyMarkAChange() {
        let rt = Runtime(state: opaque, viewport: Vec2(200, 120)) { fill, _ in
            el().size(200, 120).bg(fill)
        }
        #expect(!rt.transparent())
        _ = rt.frame(at: 0)
        #expect(!rt.needsCommit)
        #expect(rt.clearColor == opaque)
        #expect(rt.backdropDark() == true)
        rt.setTransparent(false)
        #expect(!rt.needsCommit)

        rt.setTransparent(true)
        #expect(rt.needsCommit && rt.transparent())
        #expect(rt.clearColor == .transparent)
        #expect(rt.backdropDark() == nil)
        _ = rt.frame(at: 0)
        rt.setTransparent(true)
        #expect(!rt.needsCommit)
        rt.setTransparent(false)
        #expect(rt.needsCommit && !rt.transparent())
        #expect(rt.clearColor == opaque)
        #expect(rt.backdropDark() == true)
    }

    @Test(arguments: [false, true])
    func opaqueBackdropFallbackDoesNotChangeTheSurfaceMode(authored: Bool) {
        let rt = Runtime(state: authored ? opaque : Color.transparent, viewport: Vec2(200, 120)) { fill, _ in
            el().size(200, 120).bg(fill)
        }
        _ = rt.frame(at: 0)
        rt.setTransparent(true)
        #expect(rt.clearColor == .transparent)
        rt.setBackdropOpaqueFallback(true)
        #expect(rt.transparent())
        #expect(rt.clearColor.a == 1)
        if authored { #expect(rt.clearColor == opaque) }
        #expect(rt.backdropDark() == nil)
        _ = rt.renderFrame(at: 0)
        rt.setBackdropOpaqueFallback(true)
        #expect(!rt.needsCommit)
        rt.setBackdropOpaqueFallback(false)
        #expect(rt.clearColor == .transparent && rt.needsCommit)
    }

    @Test func aCustomClearForAnUnfilledRootSurvivesRoundTrip() {
        let rt = Runtime(state: (), viewport: Vec2(200, 120)) { _, _ in el().size(200, 120) }
        rt.clearColor = opaque
        _ = rt.frame(at: 0)
        rt.setTransparent(true)
        _ = rt.frame(at: 0.1)
        rt.setTransparent(false)
        #expect(rt.clearColor == opaque)
        #expect(rt.frame(at: 0.2).clearColor == opaque.simd4(srgb: rt.srgbBlend))
    }
}
