import Testing
import RuneRef
@testable import Rune

@Suite("Porter-Duff mask layers")
struct PorterDuffLayerTests {
    let bounds = SIMD4<Float>(8, 4, 48, 24)
    let clip = SIMD4<Float>(8, 4, 56, 28)

    private func mask(_ mode: BlendMode) -> [RenderInstance] {
        let background = RenderInstance(rect: [0, 0, 64, 32], fill: [0, 0, 0, 1])
        let mask = RenderInstance(rect: [8, 4, 20, 24], fill: [1, 1, 1, 1])
        let color = RenderInstance(rect: bounds, fill: [0.5, 0.25, 0, 0.5])
        return [background, .beginLayer(bounds: bounds, clip: clip),
                mode == .dstIn ? color : mask,
                .beginLayer(bounds: bounds, clip: NO_CLIP).withBlendMode(mode),
                mode == .dstIn ? mask : color, .endLayer(), .endLayer()]
    }

    @Test func flagsAndWarmup() {
        let plain = RenderInstance.beginLayer(bounds: bounds, clip: NO_CLIP)
        var additive = plain
        additive.params.x = 1
        for mode in BlendMode.allCases {
            let isolated = additive.isolated().withBlendMode(mode)
            #expect(isolated.layerIsolated)
            #expect(isolated.layerBlendMode == mode)
            #expect(isolated.layerBlend == .plusLighter)
            #expect(isolated.withIsolated(false).params == additive.withBlendMode(mode).params)
        }
        #expect(!RenderInstance().isolated().layerIsolated)
        #expect(neededLayerFeatures([plain.isolated(), .endLayer()]).contains(.isolation))
    }

    @Test func plannerKeepsMaskLocalEvenWhenFullBoundsExceedTheDeviceLimit() {
        var outer = LayerPlanScope(begin: 0, end: 5, edges: clip, vis: clip, clip: clip)
        var inner = LayerPlanScope(begin: 2, end: 4, parent: 0, edges: clip, vis: clip)
        func plan() -> [LayerDisposition] {
            var planner = LayerPlanner()
            planner.decide(plan: [outer, inner], pools: LayerPoolSnapshot<LayerHeld>(),
                           budget: 0, isolate: true, maxDim: 64, maxTarget: 64)
            return planner.dispositions
        }
        #expect(plan() == [.inline, .inline])
        outer.isolated = true
        #expect(plan() == [.render(rect: bounds, cache: nil), .inline])
        outer.isolated = false
        inner.blendMode = .srcIn
        let isolated = LayerDisposition.render(rect: bounds, cache: nil)
        #expect(plan() == [isolated, isolated])
        outer.edges.z = 1024
        #expect(plan() == [isolated, isolated])
        outer.vis = outer.edges
        #expect(plan() == [.inline, .skip])
    }

    @Test func maskedFillDoesNotSampleTheOpaqueBackdrop() throws {
        let gpu: OffscreenGPURenderer?
        do { gpu = try OffscreenGPURenderer() }
        catch OffscreenRenderError.unavailable { gpu = nil }
        for mode in [BlendMode.srcIn, .dstIn, .srcAtop] {
            let items = mask(mode)
            let scene = CpuBootScene(instances: items, size: (64, 32), srgbBlend: true)
            #expect(scene.needsGpu() == nil)
            var surface = CpuBootTarget(width: 64, height: 32)
            _ = try CpuBoot.paint(scene, into: &surface, threads: 1)
            let cpu = surface.toRGBA8Tight()
            let frame = RenderFrame(width: 64, height: 32, srgbBlend: true, instances: items)
            let hardware = try gpu?.renderOffscreen(frame)
            let inside: SIMD4<UInt8> = mode == .srcAtop ? [255, 191, 128, 255] : [128, 64, 0, 255]
            for x in [16, 40] {
                let expected: SIMD4<UInt8> = x == 16 ? inside : [0, 0, 0, 255]
                for channel in 0..<4 {
                    let value = Int(expected[channel])
                    #expect(abs(Int(cpu[(16 * 64 + x) * 4 + channel]) - value) <= 1)
                    if let hardware { #expect(abs(Int(hardware.pixel(x: x, y: 16)[channel]) - value) <= 2) }
                }
            }
        }
    }
}
