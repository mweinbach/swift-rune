import Testing
import RuneRef
@testable import Rune

@Suite("Batched isolated layer blur", .serialized)
struct BlurAtlasTests {
    private func tile(_ bounds: SIMD4<Float>, sigma: Float,
                      opacity: Float = 1, color: SIMD4<Float> = [1, 0, 0, 1]) -> [RenderInstance] {
        [.beginLayer(bounds: bounds, clip: NO_CLIP, spec: LayerSpec(opacity: opacity, blur: sigma)),
         RenderInstance(rect: bounds, fill: color, params: [0, KIND_RECT, 0, 1]),
         .endLayer()]
    }

    private func grid(_ count: Int, sigmas: [Float] = [1.1, 2, 5]) -> RenderFrame {
        var stream: [RenderInstance] = []
        for i in 0..<count {
            let x = Float(12 + 46 * (i % 16))
            let y = Float(12 + 46 * (i / 16))
            let color: SIMD4<Float> = i.isMultiple(of: 2) ? [1, 0, 0, 1] : [0, 0.7, 1, 1]
            stream += tile([x, y, 18, 18], sigma: sigmas[i % sigmas.count], opacity: 0.85, color: color)
        }
        return RenderFrame(width: 744, height: 744, srgbBlend: true, instances: stream)
    }

    private func plan(_ frame: RenderFrame, maxDimension: UInt32 = 8192) -> BlurAtlasBatch {
        let scan = LayerScopeScan(instances: frame.instances, viewport: [Float(frame.width), Float(frame.height)])
        let plan = BlurAtlasPlan(scopes: scan.scopes, effects: scan.effects, maxDimension: maxDimension)
        return BlurAtlasBatch(plan: plan, scopes: scan.scopes, instances: frame.instances)
    }

    @Test func planningScratchTracksPeaksAndReleasesOnRest() {
        var scratch = BlurAtlasPlan.Scratch()
        func scopes(_ frame: RenderFrame) -> [LayerPlanScope] {
            LayerScopeScan(instances: frame.instances, viewport: [Float(frame.width), Float(frame.height)]).scopes
        }
        var flat = scopes(grid(16))
        for i in flat.indices { flat[i].blur = 0 }
        let empty = BlurAtlasPlan(scopes: flat, scratch: &scratch)
        #expect(empty.isEmpty)
        #expect(scratch.cpuBytes == 0)

        let batch = scopes(grid(256))
        let first = BlurAtlasPlan(scopes: batch, scratch: &scratch)
        #expect(first == BlurAtlasPlan(scopes: batch))
        let peak = scratch.cpuBytes
        #expect(peak > 0)
        let small = scopes(grid(16))
        let repeated = BlurAtlasPlan(scopes: small, scratch: &scratch)
        #expect(repeated == BlurAtlasPlan(scopes: small))
        #expect(scratch.cpuBytes == peak)
        let last = BlurAtlasPlan(scopes: batch, scratch: &scratch)
        #expect(last == first)
        #expect(scratch.cpuBytes == peak)
        scratch = .init()
        #expect(scratch.cpuBytes == 0)
    }

    @Test func tierBoundariesAndPacking() throws {
        #expect(MemoryLayout<BlurAtlasBatch.Run>.stride == 48)
        #expect(blurTier(1.33, size: [48, 32]) == .small)
        #expect(blurTier(1.34, size: [48, 32]) == .direct)
        #expect(blurTier(3, size: [48, 32]) == .direct)
        #expect(blurTier(6, size: [1, 1]) == .direct)
        #expect(blurTier(6, size: [48, 32]) == .reduced)
        let input = grid(256)
        let atlas = plan(input)
        #expect(atlas.plan.tileCount == 256)
        #expect(atlas.plan.pages.count == 1)
        #expect(atlas.plan.blurPasses == 6)
        #expect(atlas.commands.count == plan(grid(8)).commands.count)
        #expect(atlas.commands.filter { $0.op == .capture }.count == 1)
        let page = try #require(atlas.plan.pages.first)
        #expect(page.size.x % 64 == 0 && page.size.y % 64 == 0)
        #expect(page.reducedExtent != nil && page.directExtent != nil)
        let small = plan(input, maxDimension: 128)
        #expect(small.plan.pages.count > 1)
        #expect(small.plan.tileCount == 256)
        for page in small.plan.pages {
            let legal = page.tiles.allSatisfy { tile in
                tile.position.x + tile.size.x <= page.size.x && tile.position.y + tile.size.y <= page.size.y
            }
            #expect(legal && page.size.x <= 128 && page.size.y <= 128)
            for i in page.tiles.indices {
                let a = page.tiles[i]
                let disjoint = page.tiles[..<i].allSatisfy { b in
                    a.position.x + a.size.x < b.position.x || b.position.x + b.size.x < a.position.x ||
                    a.position.y + a.size.y < b.position.y || b.position.y + b.size.y < a.position.y
                }
                #expect(disjoint)
            }
        }
        #expect(plan(input, maxDimension: 12).plan.pages.isEmpty)
    }

    @Test func nestedCapturesExcludeUnsupportedSubtrees() throws {
        let bounds: SIMD4<Float> = [5, 5, 54, 54]
        var stream = [RenderInstance.beginLayer(bounds: bounds, clip: NO_CLIP, spec: LayerSpec(blur: 2))]
        stream += tile([20, 24, 16, 16], sigma: 1)
        stream.append(.endLayer())
        let batch = plan(RenderFrame(width: 64, height: 64, instances: stream))
        #expect(batch.plan.pages.map(\.depth) == [1, 0])
        #expect(batch.commands.filter { $0.op == .nested }.count == 1)
        #expect(batch.commands.filter { $0.op == .composite }.count == 1)
        let scan = LayerScopeScan(instances: stream, viewport: [64, 64])
        #expect(BlurAtlasPlan(scopes: scan.scopes, effects: [2]).pages.isEmpty)
        #expect(BlurAtlasPlan(scopes: scan.scopes, surfacePositions: [3]).pages.isEmpty)
        #expect(BlurAtlasPlan(scopes: scan.scopes, isolate: false).pages.isEmpty)
        var scopes = scan.scopes
        scopes[1].cache = (42, 1)
        #expect(BlurAtlasPlan(scopes: scopes).pages.isEmpty)
        scopes = scan.scopes
        scopes[0].blend = .plusLighter
        #expect(BlurAtlasPlan(scopes: scopes).pages.isEmpty)
    }

    #if DEBUG && (canImport(Metal) || canImport(CRuneOffscreenGL))
    private func compare(_ frame: RenderFrame, tolerance: Int) throws -> BlurAtlasStats {
        let gpu: OffscreenGPURenderer
        do { gpu = try OffscreenGPURenderer() }
        catch OffscreenRenderError.unavailable { return .init() }
        let batched = try gpu.renderOffscreen(frame)
        let stats = gpu.blurAtlasStats()
        let solo = try BlurAtlasPlan.$limitForTest.withValue(0) { try gpu.renderOffscreen(frame) }
        let maxError = zip(batched.rgba, solo.rgba).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
        #expect(maxError <= tolerance)
        #expect(gpu.blurAtlasStats().pages == 0)
        return stats
    }

    @Test func smallSigmaCompositesWithoutWorkPasses() throws {
        for sigma: Float in [0.1, 0.5, 0.9, 1.1, 1.33] {
            let stream = tile([22, 22, 20, 20], sigma: sigma)
            let stats = try compare(RenderFrame(width: 64, height: 64, srgbBlend: true, instances: stream), tolerance: 1)
            #expect(stats.blurPasses == 0)
        }
    }

    @Test func nestedOverlapsAndMixedTiersMatchIndependentFilters() throws {
        let mixed = try compare(grid(100), tolerance: 2)
        if mixed.commands != 0 { #expect(mixed.pages == 1 && mixed.blurPasses == 6) }
        let bounds: SIMD4<Float> = [8, 8, 72, 72]
        var stream = [RenderInstance.beginLayer(bounds: bounds, clip: NO_CLIP, spec: LayerSpec(blur: 2))]
        stream += tile([14, 17, 46, 37], sigma: 1.2, opacity: 0.7)
        stream += tile([34, 28, 40, 38], sigma: 6, opacity: 0.8, color: [0, 1, 0, 1])
        stream.append(.endLayer())
        let nested = try compare(RenderFrame(width: 88, height: 88, srgbBlend: true, instances: stream), tolerance: 2)
        if nested.commands != 0 { #expect(nested.pages == 2) }
    }

    @Test func reusedPageTracksOnlyPixelsRenderedIntoThatPage() throws {
        let gpu: OffscreenGPURenderer
        do { gpu = try OffscreenGPURenderer() }
        catch OffscreenRenderError.unavailable { return }
        let red: SIMD4<Float> = [1, 0, 0, 1]
        func draw(_ sigma: Float, _ opacity: Float, _ color: SIMD4<Float>,
                  nested: Bool = false) throws -> BlurAtlasStats {
            var layers = tile([22, 22, 20, 20], sigma: sigma, opacity: opacity, color: color)
            if nested {
                layers.insert(.beginLayer(bounds: [4, 4, 56, 56], clip: NO_CLIP, spec: LayerSpec(blur: 2)), at: 0)
                layers.append(.endLayer())
            }
            let frame = RenderFrame(width: 64, height: 64, srgbBlend: true, instances: layers)
            let result = try gpu.renderOffscreen(frame)
            #expect(result.pixel(x: 32, y: 32).w > 0)
            return gpu.blurAtlasStats()
        }
        let cold = try draw(1.1, 1, red)
        #expect(cold.commands > 1 && cold.blurPasses == 0)
        // A small Gaussian and the outside opacity are evaluated when composing.
        #expect(try draw(1.2, 0.5, red).commands == 1)
        #expect(try draw(2, 1, red).blurPasses == 2)
        #expect(try draw(2, 0.8, red).commands == 1)
        #expect(try draw(2.5, 0.8, red).blurPasses == 2)
        #expect(try draw(2.5, 0.8, [0, 1, 0, 1]).blurPasses == 2)
        // The inner tile remains reusable but its composite is baked into its parent.
        #expect(try draw(1.1, 1, red, nested: true).blurPasses == 2)
        #expect(try draw(1.1, 1, red, nested: true).commands == 1)
        #expect(try draw(1.1, 0.8, red, nested: true).blurPasses == 2)
        #expect(try draw(1.2, 0.8, red, nested: true).blurPasses == 2)
    }

    @Test func oversizedCaptureFallsBackBeforeDrawing() throws {
        let frame = RenderFrame(width: 80, height: 80, srgbBlend: true,
                                instances: tile([16, 16, 48, 48], sigma: 2))
        let stats = try BlurAtlasPlan.$limitForTest.withValue(32) { try compare(frame, tolerance: 0) }
        #expect(stats.pages == 0 && stats.commands == 0)
    }

    @Test func transitionsHaveConstantDrawCostAndReleaseAtRest() throws {
        let gpu: OffscreenGPURenderer
        do { gpu = try OffscreenGPURenderer() }
        catch OffscreenRenderError.unavailable { return }
        func measure(_ count: Int) throws -> (BlurAtlasStats, FrameDrawStats) {
            gpu.resetFrameDrawStats()
            _ = try gpu.renderOffscreen(grid(count))
            return (gpu.blurAtlasStats(), gpu.takeFrameDrawStats())
        }
        let (small, eight) = try measure(8)
        let (large, many) = try measure(256)
        #expect(large.pages == 1)
        #expect(large.blurPasses == 6)
        #expect(small == large)
        #expect(many == eight)
        _ = try gpu.renderOffscreen(RenderFrame(width: 744, height: 744))
        #expect(gpu.blurAtlasStats() == BlurAtlasStats())
    }
    #endif
}
