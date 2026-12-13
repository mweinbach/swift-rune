// crates/rune/src/render/native_surface_tests.rs
import Testing
@testable import Rune

@Suite("Per-placement native video rendering")
struct NativeSurfaceDrawSettingsTests {
    @Test func sharedStreamEmitsTwoIndependentDraws() throws {
        let surface = NativeSurface()
        try surface.pushBytes(.synthetic(width: 4, height: 2, index: 1), frameId: 1)
        let rt = Runtime(state: surface, viewport: Vec2(160, 60), pixelScale: 1) { source, _ in
            row().size(160, 60)
                .child(el().size(80, 60).nativeSurface(source, .fit)
                    .surfaceAnchor(.start, .end).surfaceUnscaled().imageFilter(.nearest).opacity(0.6))
                .child(el().size(80, 60).nativeSurface(source, .fill)
                    .surfaceAnchor(.end, .start).imageFilter(.linear))
        }
        let gpu = rt.renderFrame(at: 0).surfaces
        _ = rt.frame(at: 0)
        for draws in [gpu, rt.surfaces] {
            try #require(draws.count == 2)
            #expect(draws[0].surface.key == surface.key && draws[1].surface.key == surface.key)
            #expect(draws[0].fit == .fit && draws[1].fit == .fill)
            #expect(draws[0].place == SurfacePlace(anchor: (.start, .end), unscaled: true))
            #expect(draws[1].place == SurfacePlace(anchor: (.end, .start)))
            #expect(draws[0].imageFilter == .nearest && draws[1].imageFilter == .linear)
            #expect(abs(draws[0].opacity - 0.6) < 1e-6 && abs(draws[1].opacity - 1) < 1e-6)
        }
        #expect(surface.imageFilter == .linear && surface.place == .centered)
    }

    @Test func sourceSamplerSurvivesUntilExplicitlyOverridden() throws {
        let surface = NativeSurface().filtered(.nearest)
        try surface.pushBytes(.synthetic(width: 4, height: 2, index: 2), frameId: 2)
        let rt = Runtime(state: surface, viewport: Vec2(96, 24), pixelScale: 1) { source, _ in
            row().sizeFull()
                .child(el().size(32, 24).nativeSurface(source))
                .child(el().imageFilter(.linear).size(32, 24).nativeSurface(source))
                .child(el().size(32, 24).nativeSurface(source).imageFilter(.linear))
        }
        let gpu = rt.renderFrame(at: 0).surfaces
        _ = rt.frame(at: 0)
        for draws in [gpu, rt.surfaces] {
            #expect(draws.map(\.imageFilter) == [.nearest, .linear, .linear])
            #expect(draws.allSatisfy { $0.surface.key == surface.key })
        }
        #expect(surface.imageFilter == .nearest)
    }
}
