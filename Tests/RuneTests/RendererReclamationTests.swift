import Testing
import RunePerf
import RuneRef
@testable import Rune

@Suite("Renderer storage lifetime", .serialized)
struct RendererReclamationTests {
    @Test func narrowGlyphBatchReleasesTheWideArrayAfterABurst() {
        let scratch = CpuBootFillScratch()
        func capture(_ count: Int) {
            let fill = QueuedOutlineFill(rect: [0, 0, 2, 2],
                fill: OutlineFillParams(record: 1, scale: 1, pen: [0, 1]))
            let batch = CpuBootMaskBatch(Array(repeating: fill, count: count), scratch: scratch)
            withExtendedLifetime(batch) { }
        }
        capture(1_024)
        scratch.trimUnused()
        let burst = scratch.stats.bytes
        #expect(burst >= MemoryLayout<[UInt8]>.stride * 1_024)
        capture(1)
        #expect(scratch.stats.hits == 1)
        scratch.trimUnused()
        #expect(scratch.stats.bytes > 0 && scratch.stats.bytes < burst / 4)
        scratch.trimUnused()
        #expect(scratch.stats.bytes == 0)
    }

    @Test func separateOwnersContributeOnlyTheirLiveAllocationToHeap() {
        #expect(RenderHeapStorage.layers.kind == .heap)
        #expect(RenderHeapStorage.staging.kind == .heap)
        let measurement = MemoryGauge.heap("renderer lease test", registry: nil)
        var layer: RenderHeapStorage? = RenderHeapStorage(measurement)
        var staging: RenderHeapStorage? = RenderHeapStorage(measurement)
        layer?.set(512)
        staging?.set(896)
        #expect(measurement.bytes == 1_408)
        layer?.set(128)
        #expect(measurement.bytes == 1_024)
        layer = nil
        #expect(measurement.bytes == 896)
        staging = nil
        #expect(measurement.bytes == 0)
    }

    #if canImport(Metal) || canImport(CRuneOffscreenGL)
    @Test @MainActor func parkedLayersExpireUnderContinuousOrdinaryDraws() throws {
        let renderer: OffscreenGPURenderer
        do { renderer = try OffscreenGPURenderer() }
        catch OffscreenRenderError.unavailable { return }
        let rect: SIMD4<Float> = [0, 0, 24, 24]
        let paint = RenderInstance(rect: rect, fill: [0.2, 0.5, 0.8, 1], params: [0, KIND_RECT, 0, 1])
        let layer = RenderFrame(width: 32, height: 32, instances: [
            .beginLayer(bounds: rect, clip: NO_CLIP, spec: LayerSpec(opacity: 0.5)), paint, .endLayer()
        ])
        _ = try renderer.renderOffscreen(layer)
        #expect(renderer.gpuResourceUsage().count(.layerTargetsLive) == 1)
        #if canImport(Metal)
        #expect(renderer.metal.renderEngine.layersPool.cpuGaugeBytes > 0)
        #else
        #expect(renderer.gl.layerGaugeBytes > 0)
        #endif
        let simple = RenderFrame(width: 32, height: 32, instances: [paint])
        for _ in 0..<119 { _ = try renderer.renderOffscreen(simple) }
        #expect(renderer.gpuResourceUsage().count(.layerTargetsSpare) == 1)
        for _ in 0..<16 { _ = try renderer.renderOffscreen(simple) }
        #expect(renderer.gpuResourceUsage().count(.layerTargetsSpare) == 0)
        #expect(renderer.gpuResourceUsage().count(.layerTargetsLive) == 0)
    }

    @Test @MainActor func replacedPyramidAndAtlasStorageIsReleasedAtFullRest() throws {
        let renderer: OffscreenGPURenderer
        do { renderer = try OffscreenGPURenderer() }
        catch OffscreenRenderError.unavailable { return }
        func render(_ size: Int) throws -> GpuResourceUsage {
            let rect: SIMD4<Float> = [0, 0, Float(size), Float(size)]
            let frame = RenderFrame(width: size, height: size,
                glyphs: R8Atlas(width: 64, height: size), instances: [
                    RenderInstance(rect: rect, fill: [0.3, 0.5, 1, 1], params: [0, KIND_RECT, 0, 1]),
                    RenderInstance(rect: rect, fill: [0, 0, 0, 1], params: [6, KIND_BACKDROP_BLUR, 0, 1])
                ])
            _ = try renderer.renderOffscreen(frame)
            return renderer.gpuResourceUsage()
        }
        let first = try render(64)
        #expect(first.bytes(.backdropBlurPyramid) > 0)
        let larger = try render(256)
        #expect(larger.bytes(.backdropBlurPyramid) > first.bytes(.backdropBlurPyramid))
        #expect(larger.bytes(.glyphAtlas) >= 64 * 256)
        try renderer.giveBack(all: true)
        let idle = renderer.gpuResourceUsage()
        #expect(idle.bytes(.backdropBlurPyramid) == 0)
        #expect(idle.bytes(.layerTargetsSpare) == 0)
        let resumed = try render(64)
        #expect(resumed.bytes(.backdropBlurPyramid) == first.bytes(.backdropBlurPyramid))
    }
    #endif
}
