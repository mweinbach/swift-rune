import Foundation
import Testing
@testable import Rune
#if canImport(Metal) && canImport(QuartzCore)
@preconcurrency import Metal
#endif

@Suite("Device pipeline sharing and retirement")
struct DevicePipelineCacheTests {
    private final class Driver {}
    private final class Pipeline {
        var retiring: (() -> Void)?
        deinit { retiring?() }
    }

    @Test func builtinsEvictTheOldestEvenAfterAHitOrReplacement() {
        var cache = BoundedPipelineEntries<Int, Int>()
        #expect(cache.isEmpty)
        for index in 0..<16 { #expect(cache.insert(index, index) == nil) }
        #expect(cache.insert(0, 42) == 0)
        #expect(cache.get(0) == 42)
        #expect(cache.insert(16, 16) == 42)
        #expect(cache.count == 16)
        #expect(cache.get(0) == nil)
        #expect(cache.get(1) == 1)
        #expect(cache.get(16) == 16)
    }

    @Test func userShadersRefreshOnLookupAndOnReplacement() {
        var cache = BoundedPipelineEntries<Int, Int>(capacity: 3, refreshOnAccess: true)
        for index in 0..<3 { #expect(cache.insert(index, index) == nil) }
        #expect(cache.get(0) == 0)
        #expect(cache.insert(3, 3) == 1)
        #expect(cache.insert(2, 22) == 2)
        #expect(cache.insert(4, 4) == 0)
        #expect(cache.get(2) == 22)
        var disabled = BoundedPipelineEntries<Int, Int>(capacity: 0, refreshOnAccess: true)
        #expect(disabled.insert(42, 44) == 44)
        #expect(disabled.isEmpty)
    }

    @Test func finalOwnerAndDeviceLossRetireExactlyOneGeneration() {
        let device = Driver()
        defer { withExtendedLifetime(device) {} }
        let id = ObjectIdentifier(device)
        let registry = DevicePipelineRegistry()
        var evictions = 0
        var first: DevicePipelineGuard? = registry.register(id) { evictions += 1 }
        let sibling = registry.register(id)
        #expect(first?.isEvicted == false)
        let pipeline = registry.resolve(device: id, family: "shader", module: 1, variant: 1) { Pipeline() }
        first = nil
        #expect(registry.resolve(device: id, family: "shader", module: 1, variant: 1) { Pipeline() } === pipeline)
        #expect(evictions == 0)
        sibling.evict()
        #expect(sibling.isEvicted)
        #expect(registry.count(for: id) == 0)
        #expect(evictions == 1)
        var next: DevicePipelineGuard? = registry.register(id) { evictions += 1 }
        sibling.evict()
        #expect(next?.isEvicted == false)
        #expect(registry.resolve(device: id, family: "shader", module: 1, variant: 1) { Pipeline() } !== pipeline)
        next = nil
        #expect(!registry.isRegistered(id))
        #expect(evictions == 2)
    }

    @Test func variantsDevicesAndSourceGenerationsStayIndependent() {
        let a = Driver(), b = Driver()
        let registry = DevicePipelineRegistry()
        let first = ObjectIdentifier(a), second = ObjectIdentifier(b)
        let leases = [registry.register(first), registry.register(second)]
        defer { withExtendedLifetime((a, b, leases)) {} }
        var constructions = 0
        func get(_ id: ObjectIdentifier, _ source: Int = 1, _ variant: Int = 1, _ family: String = "shader") -> Pipeline {
            registry.resolve(device: id, family: family, module: source, variant: variant) {
                constructions += 1
                return Pipeline()
            }
        }
        let primary = get(first)
        let other = get(second)
        let blur = get(first, 1, 1, "blur")
        #expect(primary !== other)
        #expect(primary !== blur)
        #expect(primary === get(first))
        #expect(primary !== get(first, 2))
        #expect(primary !== get(first, 1, 2))
        #expect(constructions == 5)
        registry.invalidate(device: first, family: "shader")
        #expect(registry.count(for: first) == 1)
        #expect(get(first, 1, 1, "blur") === blur)
        #expect(get(first) !== primary)
        #expect(get(second) === other)
        #expect(constructions == 6)
    }

    @Test func optionalPipelineResultDoesNotMakeAMissLookLikeACachedNil() throws {
        let device = Driver()
        let id = ObjectIdentifier(device)
        let registry = DevicePipelineRegistry()
        let owner = registry.register(id)
        defer { withExtendedLifetime((device, owner)) {} }
        var calls = 0
        func make() -> Pipeline? {
            registry.resolve(device: id, family: "damage_clear", module: 0, variant: 1) { () -> Pipeline? in
                calls += 1
                return Pipeline()
            }
        }
        let first = try #require(make())
        #expect(first === make())
        #expect(calls == 1)
    }

    @Test func nestedColdBuildsDoNotReplaceTheLiveRendererEvenAfterThrowing() {
        struct Rejected: Error {}
        let device = Driver()
        let id = ObjectIdentifier(device)
        let registry = DevicePipelineRegistry()
        let owner = registry.register(id)
        defer { withExtendedLifetime((device, owner)) {} }
        func get() -> Pipeline { registry.resolve(device: id, family: "shader", module: 0, variant: 0) { Pipeline() } }
        let live = get()
        #expect(throws: Rejected.self) {
            try DevicePipelineRegistry.withoutCache {
                #expect(registry.register(id).isEvicted)
                let cold = get()
                let second = DevicePipelineRegistry.withoutCache { get() }
                #expect(cold !== live)
                #expect(second !== cold)
                #expect(get() !== live)
                throw Rejected()
            }
        }
        #expect(!DevicePipelineRegistry.isBypassed)
        #expect(get() === live)
    }

    @Test func invalidationDuringACompileDoesNotResurrectTheOldProgram() {
        let device = Driver()
        let id = ObjectIdentifier(device)
        let registry = DevicePipelineRegistry()
        let lease = registry.register(id)
        defer { withExtendedLifetime((device, lease)) {} }
        let stale = registry.resolve(device: id, family: "shader", module: 0, variant: 0) {
            registry.invalidate(device: id, family: "shader")
            return Pipeline()
        }
        #expect(registry.count(for: id) == 0)
        let current = registry.resolve(device: id, family: "shader", module: 0, variant: 0) { Pipeline() }
        #expect(stale !== current)
        var released = false
        func install() {
            let extra = registry.resolve(device: id, family: "layer", module: 0, variant: 0) { Pipeline() }
            extra.retiring = { released = registry.count(for: id) == 1 }
        }
        install()
        registry.invalidate(device: id, family: "layer")
        #expect(released)
    }

    #if canImport(Metal) && canImport(QuartzCore)
    @Test func actualMetalStatesAreSharedAcrossWindowsAndSurviveModuleTrim() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        _ = try ShaderLibraryCache.loadsForTesting(allowPrecompiled: false) {
            let first = try MetalRenderer(device: device)
            let live = first.renderEngine.pipelineSRGB
            let sibling = try MetalRenderer(device: device)
            #expect(live === sibling.renderEngine.pipelineSRGB)
            #expect(ShaderLibraryCache.pipelineCount(device: device, named: "shader") == 1)
            first.dropShaderModules()
            let next = try MetalRenderer(device: device)
            #expect(live === next.renderEngine.pipelineSRGB)
            ShaderLibraryCache.invalidate(device: device, named: "shader")
            #expect(ShaderLibraryCache.pipelineCount(device: device, named: "shader") == 0)
            let fresh = try MetalRenderer(device: device)
            #expect(ShaderLibraryCache.pipelineCount(device: device, named: "shader") == 1)
            fresh.gpuTracker.markLost(reason: "test driver removed")
            #expect(ShaderLibraryCache.pipelineCount(device: device) == 0)
            withExtendedLifetime((first, sibling, next, fresh)) {}
        }
    }
    #endif
}
