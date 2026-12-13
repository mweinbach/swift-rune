#if canImport(Metal)
import Metal
#endif
import Testing
import RuneRef
@testable import Rune

@Suite("Unchanged layer plans")
struct LayerPlanGuardTests {
    private var bounds: SIMD4<Float> { SIMD4(0, 0, 40, 24) }

    private func frame() -> RenderFrame {
        let item = RenderInstance(rect: bounds, fill: SIMD4(1, 0, 0, 1), clip: NO_CLIP)
        return RenderFrame(width: 48, height: 24, clearColor: .zero, instances: [
            .beginLayer(bounds: bounds, clip: NO_CLIP, spec: LayerSpec(opacity: 0.6)),
            item, .endLayer(), RenderInstance(rect: SIMD4(40, 0, 8, 24), fill: SIMD4(0, 0, 1, 1), clip: NO_CLIP)
        ])
    }

    private func key(_ scene: RenderFrame, epoch: UInt64 = 1, target: UInt32 = 0,
                     storage: GpuTextureFormat = .rgba8Unorm, budget: UInt64 = 1024,
                     bindings: UInt64 = 1, extras: Int = 0, isolate: Bool = true,
                     breakers: PipelineBreakers? = nil) -> LayerPlanGuard? {
        LayerPlanGuard(frame: scene, geometry: epoch, viewport: (scene.width, scene.height),
                       format: target, storage: storage, cacheBudget: budget, bindings: bindings,
                       extraFormats: extras, isolation: isolate, breakers: breakers)
    }

    @Test func identityIncludesPolicyViewportAndSurfaceFences() throws {
        var scene = frame()
        let base = try #require(key(scene))
        #expect(MemoryLayout<LayerPlanGuard?>.stride <= 72)
        #expect(key(scene, epoch: 0) == nil)
        #expect(key(scene, epoch: 2) != base)
        #expect(key(scene, target: 1) != base)
        #expect(key(scene, storage: .rgba16Float) != base)
        #expect(key(scene, budget: 0) != base)
        #expect(key(scene, bindings: 2) != base)
        #expect(key(scene, extras: 1) != base)
        #expect(key(scene, isolate: false) != base)
        scene.width += 1
        #expect(key(scene) != base)
        scene.width -= 1
        scene.srgbBlend.toggle()
        #expect(key(scene) != base)
        scene.srgbBlend.toggle()
        scene.surfaces = [SurfaceDraw(surface: NativeSurface(), beforeInstance: 3, rect: bounds)]
        let withSurface = try #require(key(scene))
        #expect(withSurface != base)
        scene.surfaces[0].beforeInstance = 2
        #expect(key(scene) != withSurface)
        scene.surfaces[0].beforeInstance = 3
        #expect(key(scene) == withSurface)
    }

    @Test func inFlightAndBrokenPipelinesAndPendingMasksCannotCrossPlans() throws {
        let breakers = PipelineBreakers()
        var scene = frame()
        let untried = try #require(key(scene, breakers: breakers))
        let ticket = breakers.beginCheck(.isolation)
        #expect(key(scene, breakers: breakers) == nil)
        _ = breakers.settle(.isolation, generation: ticket, working: true)
        let working = try #require(key(scene, breakers: breakers))
        #expect(working != untried)
        breakers.mark(.layerBlur, broken: true)
        let broken = try #require(key(scene, breakers: breakers))
        #expect(broken != working)
        breakers.setForcedRefusalForTesting(.plusLighter, refused: true)
        #expect(key(scene, breakers: breakers) != broken)
        scene.filters.layerMasks = [LayerMaskDraw(layerInstance: 0, boxRect: bounds, angle: 0,
                                                 stops: [(0, 0), (1, 1)])]
        #expect(key(scene) == nil)
    }

    @Test func subrangesCanEndBesideAnIsolationButNeverInsideIt() {
        let scene = frame()
        let items = [scene.instances[3], scene.instances[0]] + Array(scene.instances.prefix(3))
            + [RenderInstance.endLayer(), scene.instances[3]]
        let scan = LayerScopeScan(instances: Array(items), viewport: SIMD2(48, 24))
        #expect(!LayerScopeScan.splitsLayer(0..<1, scopes: scan.scopes))
        #expect(!LayerScopeScan.splitsLayer(1..<6, scopes: scan.scopes))
        #expect(!LayerScopeScan.splitsLayer(6..<7, scopes: scan.scopes))
        #expect(LayerScopeScan.splitsLayer(0..<3, scopes: scan.scopes))
        #expect(LayerScopeScan.splitsLayer(2..<5, scopes: scan.scopes))
        #expect(LayerScopeScan.splitsLayer(5..<7, scopes: scan.scopes))
        #expect(LayerScopeScan.splitsLayer(4..<4, scopes: scan.scopes))
    }

    @Test func exactUploadDiffCanKeepOnlyChangesOutsideLayerIntervals() {
        let first = frame()
        func plan(_ scene: RenderFrame, _ previous: InstanceUploadBaseline?, _ shadow: Bool) -> InstanceWritePlan {
            InstanceWritePlan(previous: previous, instances: scene.instances, stream: nil,
                environment: UploadEnvironment(scene, device: 1, bufferGen: 1, bufferSize: 4096), keepShadow: shadow)
        }
        for shadow in [true, false] {
            let initial = plan(first, nil, shadow)
            #expect(!initial.keepsLayerGeometry(previousCount: nil))
            let previous = initial.baseline
            #expect(plan(first, previous, shadow).keepsLayerGeometry(previousCount: previous.count))
            var scene = first
            scene.instances[3].fill = SIMD4(0, 1, 0, 1)
            #expect(plan(scene, previous, shadow).keepsLayerGeometry(previousCount: previous.count) == shadow)
            scene.instances[1].rect.x = 2
            #expect(!plan(scene, previous, shadow).keepsLayerGeometry(previousCount: previous.count))
            scene.instances[1] = first.instances[1]
            scene.instances.removeLast()
            #expect(!plan(scene, previous, shadow).keepsLayerGeometry(previousCount: previous.count))
        }
    }

    #if canImport(CRuneOffscreenGL) && !canImport(Metal)
    @Test @MainActor func rebasedPlanKeepsPlacementButRefreshesChangedImagePixels() throws {
        let renderer = try OffscreenGPURenderer()
        var scene = frame()
        scene.instances[1].params = SIMD4(0, KIND_IMAGE, 0, 1)
        scene.instances[1].fill = SIMD4(repeating: 1)
        scene.instances[1].uv = SIMD4(0, 0, 1, 1)
        scene.imagePages = [RGBA8Atlas(texels: [255, 0, 0, 255])]
        let cold = try renderer.renderOffscreen(scene)
        let first = cold.pixel(x: 12, y: 12)
        #expect(first.x > first.y)
        #expect(renderer.gl.keptLayerFrames == 0 && renderer.gl.keptNativePlans == 0)
        let oldStorage = scene.instances
        scene.instances = oldStorage.map { $0 }
        #expect(try renderer.renderOffscreen(scene).rgba == cold.rgba)
        #expect(renderer.gl.keptLayerFrames == 1 && renderer.gl.keptNativePlans == 1)
        #expect(renderer.layerStats().extraPasses == 0)
        scene.imagePages[0].texels = [0, 255, 0, 255]
        let second = try renderer.renderOffscreen(scene).pixel(x: 12, y: 12)
        #expect(second.y > second.x)
        #expect(renderer.gl.keptLayerFrames == 2 && renderer.gl.keptNativePlans == 2)
        #expect(renderer.layerStats().extraPasses == 1)
        scene.instances[1].rect.x += 18
        let moved = try renderer.renderOffscreen(scene)
        #expect(moved.pixel(x: 12, y: 12).w == 0)
        #expect(renderer.gl.keptLayerFrames == 2 && renderer.gl.keptNativePlans == 2)
        _ = try renderer.renderOffscreen(scene)
        #expect(renderer.gl.keptLayerFrames == 3 && renderer.gl.keptNativePlans == 3)
        try renderer.setLayerCacheBudget(0)
        _ = try renderer.renderOffscreen(scene)
        #expect(renderer.gl.keptNativePlans == 3)
        withExtendedLifetime(oldStorage) {}
    }
    #endif
}


#if canImport(Metal)
extension LayerPlanGuardTests {
    @Test @MainActor func targetShapesAndConfirmedAdmissionsGateMetalPlanKeeps() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let pool = LayersPool()
        var scene = frame()
        let receipt = try #require(key(scene))
        func prepare() {
            pool.prepareLayers(device: device, instances: scene.instances, viewport: SIMD2(48, 24))
            pool.rememberLayerPlan(receipt)
        }
        prepare()
        let texture = try #require(pool.targetEntry(at: 0)?.slot.texture)
        let frameNumber = pool.frameNumber
        #expect(pool.keepLayerPlan(receipt, tracker: nil))
        #expect(pool.frameNumber == frameNumber + 1)
        #expect(pool.targetEntry(at: 0)?.slot.texture === texture)
        #expect(!pool.keepLayerPlan(key(scene, bindings: 42), tracker: nil))
        #expect(!pool.keepLayerPlan(receipt, tracker: ResidentLayerTracker()))
        pool.giveBack(all: true)
        #expect(!pool.keepLayerPlan(receipt, tracker: nil))

        scene.instances[0].params.w = 1
        scene.instances[0].radii = packU64ToFloat4(3)
        scene.instances[0].uv = packU64ToFloat4(7)
        prepare()
        #expect(!pool.keepLayerPlan(receipt, tracker: nil))
        pool.finishCachedLayer(at: 0, node: 3, signature: 7)
        #expect(!pool.keepLayerPlan(receipt, tracker: nil))
        prepare()
        #expect(pool.keepLayerPlan(receipt, tracker: nil))
        pool.setCacheBudget(0)
        #expect(!pool.keepLayerPlan(receipt, tracker: nil))
    }
}
#endif
