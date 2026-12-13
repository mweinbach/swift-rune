// crates/rune/src/render/backdrop_tests.rs and rune-render/src/residency/layer_pools.rs
import Testing
@testable import Rune

@Suite("Active and idle blur surfaces")
struct BackdropResidencyTests {
    @Test func combinedRenderersKeepOnlyActiveBackdropAllocationsPinned() {
        var main = GpuResourceUsage()
        main[.backdropCopies].add(bytes: 256)
        main[.backdropBlurPyramid].add(bytes: 512, count: 3)
        main[.layerBlurScratch].add(bytes: 64)
        main.pinnedBackdrops.add(bytes: 256)
        var child = GpuResourceUsage()
        child[.backdropCopies].add(bytes: 32)
        child[.backdropBlurPyramid].add(bytes: 48, count: 2)
        child.pinnedBackdrops.add(bytes: 80, count: 3)
        main.includeSecondary(child)
        let blur = main.windowResidency()[.blurSurfaces]
        #expect(blur.pinnedBytes == 336)
        #expect(blur.evictableBytes == 576)
        #expect(blur.allocatedBytes == 912 && blur.allocations == 8)
        #expect(blur.usedBytes == blur.pinnedBytes)
    }

    #if canImport(Metal) || canImport(CRuneOffscreenGL)
    @Test func activeSurvivesRestAndIdleReleasesBeforeLazyRecreation() throws {
        let renderer = try OffscreenGPURenderer()
        let target = try Offscreen(device: GpuFrameDevice(renderer), width: 256, height: 256)
        let fill = RenderInstance(rect: [0, 0, 256, 256], fill: [0.2, 0.3, 0.4, 1], clip: NO_CLIP)
        let blur = RenderInstance(rect: [32, 32, 96, 48], fill: [0, 0, 0, 1],
                                  params: [8, KIND_BACKDROP_BLUR, 0, 1], clip: NO_CLIP)
        func paint(_ instances: [RenderInstance]) throws -> OwnerResidency {
            renderer.prepare(RenderFrame(width: 256, height: 256, srgbBlend: true, instances: instances))
            try renderer.draw(into: target)
            return renderer.windowResidency()[.blurSurfaces]
        }
        let active = try paint([fill, blur])
        #expect(active.pinnedBytes > 0)
        try renderer.giveBack()
        #expect(renderer.windowResidency()[.blurSurfaces].pinnedBytes == active.pinnedBytes)

        let idle = try paint([fill])
        #expect(idle.pinnedBytes == 0)
        #expect(idle.evictableBytes > 0)
        try renderer.giveBack()
        #expect(renderer.windowResidency()[.blurSurfaces] == .zero)

        let recreated = try paint([fill, blur])
        #expect(recreated.pinnedBytes == active.pinnedBytes)
        try renderer.giveBack(all: true)
        #expect(renderer.windowResidency()[.blurSurfaces] == .zero)
    }
    #endif
}
