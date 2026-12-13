#if canImport(Metal) && canImport(QuartzCore)
@preconcurrency import Metal
import Testing
@testable import Rune

@Suite("Metal shared layer descriptors")
struct MetalLayerDescriptorTests {
    private let bounds = SIMD4<Float>(2, 3, 38, 20)

    private func frame(opacity: Float = 0.5, count: Int = 1) -> RenderFrame {
        var instances: [RenderInstance] = []
        for i in 0..<count {
            let left = Float(i % 4)
            let rect = bounds + SIMD4(left, 0, 0, 0)
            instances += [.beginLayer(bounds: rect, clip: NO_CLIP, spec: LayerSpec(opacity: opacity)),
                          RenderInstance(rect: rect, fill: SIMD4(1, 0, 0, 1)), .endLayer()]
        }
        return RenderFrame(width: 48, height: 32, clearColor: .zero, instances: instances)
    }

    @Test @MainActor func identicalCompositesSkipWritesAndAnABARestoreResendsTheQuad() throws {
        let renderer = try MetalRenderer()
        let pool = renderer.layersPool
        let initial = try renderer.renderOffscreen(frame())
        let first = pool.descriptorWrites
        #expect(first >= 3)
        #expect(try renderer.renderOffscreen(frame()).rgba == initial.rgba)
        #expect(pool.descriptorWrites == first)
        #expect(pool.descriptorSkips >= 2)
        let other = try renderer.renderOffscreen(frame(opacity: 0.9))
        #expect(other.rgba != initial.rgba)
        let second = pool.descriptorWrites
        #expect(second > first)
        #expect(try renderer.renderOffscreen(frame()).rgba == initial.rgba)
        #expect(pool.descriptorWrites > second)
    }

    @Test @MainActor func nestedAndFilteredCompositesSurviveSlabGrowthAndRest() throws {
        let renderer = try MetalRenderer()
        let pool = renderer.layersPool
        var filtered = frame()
        let mask = LayerMaskDraw(layerInstance: 0, boxRect: bounds, angle: 0, stops: [(0, 0), (1, 1)])
        filtered.instances[0].params.w = layerMaskParam
        filtered.instances[0].uv = packU64ToFloat4(mask.stateHash)
        filtered.filters.layerMasks = [mask]
        let before = try renderer.renderOffscreen(filtered)
        let writes = pool.descriptorWrites
        #expect(try renderer.renderOffscreen(filtered).rgba == before.rgba)
        #expect(pool.descriptorWrites == writes)
        let other = LayerMaskDraw(layerInstance: 0, boxRect: bounds, angle: 0, stops: [(0, 1), (1, 0)])
        var reversed = filtered
        reversed.instances[0].uv = packU64ToFloat4(other.stateHash)
        reversed.filters.layerMasks = [other]
        #expect(try renderer.renderOffscreen(reversed).rgba != before.rgba)
        #expect(pool.descriptorWrites > writes)
        var many = frame(count: 75)
        many.instances.insert(.beginLayer(bounds: SIMD4(0, 0, 48, 32), clip: NO_CLIP,
                                          spec: LayerSpec(opacity: 0.65)), at: 0)
        many.instances.append(.endLayer())
        let nested = try renderer.renderOffscreen(many)
        #expect(try renderer.renderOffscreen(many).rgba == nested.rgba)
        #expect(try renderer.renderOffscreen(filtered).rgba == before.rgba)
        pool.trimUnused(bytesPerPixel: 8)
        #expect(try renderer.renderOffscreen(filtered).rgba == before.rgba)
        renderer.giveBack(all: true)
        #expect(pool.descriptorLanes == 0)
        #expect(try renderer.renderOffscreen(filtered).rgba == before.rgba)
    }

    @Test @MainActor func heldCommandsUseIndependentLanesAndTheFourthFallsBack() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let commands = try (0..<4).map { _ in try #require(queue.makeCommandBuffer()) }
        let plan = [LayerDisposition.render(rect: bounds, cache: nil)]
        let storage = MetalLayerSlabs()
        var lanes: [MetalLayerDescriptorFrame] = []
        for i in 0..<3 {
            let frame = try #require(storage.begin(device: device, command: commands[i],
                                                   dispositions: plan, tiles: 0, context: .init()))
            #expect(!lanes.contains { $0 === frame })
            frame.finish(command: commands[i], valid: true)
            lanes.append(frame)
        }
        #expect(storage.begin(device: device, command: commands[3],
                              dispositions: plan, tiles: 0, context: .init()) == nil)
        commands[1].commit()
        commands[1].waitUntilCompleted()
        let available = try #require(storage.begin(device: device, command: commands[3],
                                                    dispositions: plan, tiles: 0, context: .init()))
        #expect(available === lanes[1])
        available.finish(command: commands[3], valid: true)
    }
}
#endif
