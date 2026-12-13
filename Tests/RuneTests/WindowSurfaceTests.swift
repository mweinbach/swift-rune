import Testing
@testable import Rune

@Suite("Window alpha surfaces and backdrop handover")
struct WindowSurfaceTests {
    @Test func appAndWindowBuilderKeepSeparatePreferences() {
        let base = App<Int>(title: "Alpha", size: Vec2(100, 70), state: 0) { _, _ in el() }
        let app = base.transparent().windowBackdrop(.blur)
        let spec = AppWindowSpec(app: app, key: "alpha")
        #expect(!base.windowOptionsValue.transparent)
        #expect(app.windowOptionsValue.transparent)
        #expect(spec.options.transparent)
        #expect(!spec.transparent(false).options.transparent)
        #expect(spec.transparent(false).windowBackdrop == .blur)
    }

    @Test func explicitSurfaceWinsAndTheRequestedBackdropSurvives() {
        let effects = WindowEffects()
        let opaque = effects.surfaceTarget(requested: .mica, explicit: false, supported: true, awaitingGPU: true)
        #expect(opaque == false)
        #expect(effects.requestedBackdrop == .mica)
        #expect(!effects.awaitingBackdropSurface)
        #expect(effects.surfaceTarget(requested: nil, explicit: nil, supported: true, awaitingGPU: false) == nil)
        #expect(effects.surfaceTarget(requested: nil, explicit: true, supported: true, awaitingGPU: false) == true)
        #expect(effects.requestedBackdrop == .mica)
    }

    @Test func backdropOnlyDefersOnceAndDoesNotForceOpaqueOnRemoval() {
        let effects = WindowEffects()
        #expect(effects.surfaceTarget(requested: .blur, explicit: nil, supported: false, awaitingGPU: true) == nil)
        #expect(effects.awaitingBackdropSurface)
        #expect(effects.surfaceTarget(requested: nil, explicit: nil, supported: true, awaitingGPU: false) == true)
        #expect(!effects.awaitingBackdropSurface)
        effects.transparent = true
        #expect(effects.surfaceTarget(requested: WindowBackdrop.none, explicit: nil, supported: true, awaitingGPU: false) == nil)
        #expect(effects.requestedBackdrop == .none)
        #expect(effects.transparent)
    }

    @Test func unsupportedOrSupersededBackdropCannotSwitchTheSurfaceLater() {
        let effects = WindowEffects()
        #expect(effects.surfaceTarget(requested: .blur, explicit: nil, supported: false, awaitingGPU: false) == nil)
        #expect(!effects.awaitingBackdropSurface)
        #expect(effects.surfaceTarget(requested: .acrylic, explicit: nil, supported: false, awaitingGPU: true) == nil)
        #expect(effects.awaitingBackdropSurface)
        #expect(effects.surfaceTarget(requested: WindowBackdrop.none, explicit: nil, supported: true, awaitingGPU: false) == nil)
        #expect(!effects.awaitingBackdropSurface)
        #expect(effects.surfaceTarget(requested: nil, explicit: nil, supported: true, awaitingGPU: false) == nil)
    }

    @Test func transparentClearSurvivesARebuildWithAnOpaqueRoot() {
        let rt = Runtime(state: false, viewport: Vec2(24, 18)) { state, _ in
            el().size(24, 18).bg(state ? .white : .black)
        }
        #expect(!rt.transparent())
        rt.setTransparent(true)
        let a = rt.frame(at: 0)
        #expect(rt.transparent())
        #expect(a.clearColor == .zero)
        rt.update { state, _ in state = true }
        let b = rt.renderFrame(at: 1)
        #expect(b.clearColor == .zero)
        rt.setBackdropOpaqueFallback(true)
        let fallback = rt.renderFrame(at: 2)
        #expect(fallback.clearColor == Color.white.simd4(srgb: rt.srgbBlend))
        rt.setTransparent(false)
        #expect(!rt.transparent())
        #expect(!rt.windowEffects.backdropOpaqueFallback)
        #expect(rt.frame(at: 3).clearColor == Color.white.simd4(srgb: rt.srgbBlend))
    }

    @Test(arguments: [true, false])
    func opaqueFallbackChoosesTheWindowThemeWhenTheRootIsTranslucent(dark: Bool) {
        let rt = Runtime(state: 0, viewport: Vec2(10, 10), systemDark: dark) { _, _ in
            el().size(10, 10).bg(Color(r: 1, g: 0, b: 0, a: 0.2))
        }
        rt.setTransparent(true)
        rt.setBackdropOpaqueFallback(true)
        _ = rt.frame(at: 0)
        #expect(rt.clearColor.a == 1)
        #expect(rt.clearColor.r == (dark ? 0.16 : 0.96))
        rt.setBackdropOpaqueFallback(false)
        #expect(rt.frame(at: 1).clearColor == .zero)
    }
}
