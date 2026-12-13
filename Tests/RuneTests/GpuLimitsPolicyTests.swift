import Foundation
import Testing
@testable import Rune

@Suite("Device startup limits and feature gates")
struct GpuLimitsPolicyTests {
    private var desktop: GpuDeviceLimits {
        var caps = GpuDeviceLimits.defaults
        caps.maxTextureArrayLayers = 2048
        caps.maxBindGroups = 8
        caps.maxSampledTexturesPerShaderStage = 48
        caps.maxStorageBuffersPerShaderStage = 16
        caps.maxNonSamplerBindings = 1_000_000
        caps.maxImmediateSize = 128
        caps.minUniformBufferOffsetAlignment = 64
        caps.minStorageBufferOffsetAlignment = 32
        caps.maxMultiviewViewCount = 4
        caps.maxBindingArrayElementsPerShaderStage = 500_000
        caps.maxBindingArraySamplerElementsPerShaderStage = 1_000
        caps.maxBindingArrayAccelerationStructureElementsPerShaderStage = 16
        caps.maxMeshOutputVertices = 256
        caps.maxMeshMultiviewViewCount = 4
        caps.maxBlasPrimitiveCount = 1 << 24
        caps.maxRayDispatchCount = 1 << 20
        caps.maxBufferSize = 1 << 34
        caps.maxStorageBufferBindingSize = 1 << 32
        return caps
    }

    private var baseline: GpuDeviceLimits {
        var base = GpuDeviceLimits.defaults
        base.maxBufferSize = desktop.maxBufferSize
        base.maxStorageBufferBindingSize = desktop.maxStorageBufferBindingSize
        base.maxNonSamplerBindings = GpuLimits.maxViews
        return base
    }

    @Test func modifierRaisesOnlyRequestedLimitsAndNeverDropsTheBaseline() {
        let result = GpuLimits.applyWith(baseline: baseline, adapter: desktop) { adapter, request in
            request.maxTextureArrayLayers = adapter.maxTextureArrayLayers
            request.maxBindGroups = .max
            request.maxUniformBuffersPerShaderStage = 0
            request.maxNonSamplerBindings = 512
            request.minUniformBufferOffsetAlignment = 1024
            request.minStorageBufferOffsetAlignment = 512
        }
        var expected = baseline
        expected.maxTextureArrayLayers = desktop.maxTextureArrayLayers
        expected.maxBindGroups = desktop.maxBindGroups
        #expect(result == expected)
        #expect(result.checkLimits(desktop))
        for requested: UInt32 in [65_536, .max] {
            let raised = GpuLimits.applyWith(baseline: baseline, adapter: desktop) { _, limits in
                limits.maxNonSamplerBindings = requested
            }
            #expect(raised.maxNonSamplerBindings == min(requested, desktop.maxNonSamplerBindings))
        }
    }

    @Test func offsetAlignmentsRoundUpBeforeMeetingBothBounds() {
        for values: (UInt32, UInt32, UInt32, UInt32) in [
            (100, 48, 128, 64), (0, 16, 64, 32), (.max, .max, 256, 256),
            (64, 32, 64, 32), (129, 129, 256, 256)
        ] {
            let result = GpuLimits.applyWith(baseline: baseline, adapter: desktop) { _, limits in
                limits.minUniformBufferOffsetAlignment = values.0
                limits.minStorageBufferOffsetAlignment = values.1
            }
            #expect(result.minUniformBufferOffsetAlignment == values.2)
            #expect(result.minStorageBufferOffsetAlignment == values.3)
            #expect(result.checkLimits(desktop))
        }
    }

    @Test func gatedFieldsRequireTheFeaturesForTheirOwnResourceKind() {
        func request(_ features: GpuRequiredFeatures) -> GpuDeviceLimits {
            GpuLimits.applyWith(baseline: baseline, adapter: desktop, requiredFeatures: features) {
                adapter, limits in limits = adapter
            }
        }
        let disabled = request([])
        #expect(disabled.maxImmediateSize == 0 && disabled.maxMultiviewViewCount == 0)
        #expect(disabled.maxBindingArrayElementsPerShaderStage == 0)
        #expect(disabled.maxBindingArraySamplerElementsPerShaderStage == 0)
        #expect(disabled.maxBindingArrayAccelerationStructureElementsPerShaderStage == 0)
        #expect(disabled.maxMeshOutputVertices == 0 && disabled.maxMeshMultiviewViewCount == 0)
        #expect(disabled.maxBlasPrimitiveCount == 0 && disabled.maxRayDispatchCount == 0)
        #expect(disabled.maxTextureArrayLayers == 2048 && disabled.checkLimits(desktop))
        let enabled = request([.immediates, .multiview, .textureBindingArray, .experimentalMeshShader])
        #expect(enabled.maxImmediateSize == 128 && enabled.maxMultiviewViewCount == 4)
        #expect(enabled.maxBindingArrayElementsPerShaderStage == 500_000)
        #expect(enabled.maxBindingArraySamplerElementsPerShaderStage == 1000)
        #expect(enabled.maxBindingArrayAccelerationStructureElementsPerShaderStage == 0)
        #expect(enabled.maxMeshOutputVertices == 256 && enabled.maxMeshMultiviewViewCount == 0)
        #expect(enabled.maxBlasPrimitiveCount == 0 && enabled.maxRayDispatchCount == 0)
        #expect(enabled.checkLimits(desktop))
        let ray = request([.accelerationStructureBindingArray, .experimentalMeshShader,
                           .experimentalMeshShaderMultiview, .experimentalRayQuery, .experimentalRayTracingPipelines])
        #expect(ray.maxBindingArrayAccelerationStructureElementsPerShaderStage == 16)
        #expect(ray.maxMeshMultiviewViewCount == 4)
        #expect(ray.maxBlasPrimitiveCount == 1 << 24 && ray.maxRayDispatchCount == 1 << 20)
    }

    @Test func optInRetainsOnlyRequestedExperimentalFeaturesAdvertisedByTheDevice() {
        let stable: GpuRequiredFeatures = [.timestampQuery, .immediates, .polygonModeLine]
        let mixed = stable.union(.allExperimental)
        #expect(GpuExperimentalFeatures.disabled.filter(mixed) == stable)
        #expect(GpuExperimentalFeatures.enabled.filter(mixed) == mixed)
        for flag in [GpuExperimentalFeatures.disabled, .enabled] {
            for adapter in [stable, mixed, stable.union(.experimentalRayQuery)] {
                for optional in [stable, .experimentalRayQuery, mixed] {
                    let (required, token) = flag.resolve(adapter: adapter, optional: optional)
                    #expect(required == adapter.intersection(flag.filter(optional)))
                    #expect(token.isEnabled == !required.isDisjoint(with: .allExperimental))
                }
            }
        }
        let wanted: GpuRequiredFeatures = [.timestampQuery, .polygonModeLine, .experimentalRayQuery]
        #expect(GpuBackendPolicy.missingForNative(wanted, native: .timestampQuery, experimental: .disabled)
                == .polygonModeLine)
        #expect(GpuBackendPolicy.missingForNative(wanted, native: .timestampQuery, experimental: .enabled)
                == [.polygonModeLine, .experimentalRayQuery])
    }

    @Test func modifiersAreInstalledBeforeInvalidationAndCalledOutsideTheLock() {
        let policy = GpuLimits.Store()
        #expect(policy.current() == nil)
        var installed = false
        policy.install({ adapter, limits in
            limits.maxTextureArrayLayers = adapter.maxTextureArrayLayers
            policy.set(nil)
        }, invalidate: { installed = policy.current() != nil })
        #expect(installed)
        #expect(policy.apply(baseline: baseline, adapter: desktop).maxTextureArrayLayers == 2048)
        #expect(policy.current() == nil)
        #expect(policy.apply(baseline: baseline, adapter: desktop) == baseline)
    }

    @Test func bufferAndViewBudgetsSpanNativeBrowserAndComputelessGles() {
        for count: UInt32 in [1_000_000, 65_536, 16_384, 8_192, 4_096, 1024] {
            var caps = desktop
            caps.maxNonSamplerBindings = count
            let required = GpuLimits.baseline(adapter: caps)
            #expect(required.maxNonSamplerBindings == min(count, 16_384))
            #expect(required.maxBufferSize == caps.maxBufferSize)
            #expect(required.maxStorageBufferBindingSize == caps.maxStorageBufferBindingSize)
            #expect(required.checkLimits(caps))
        }
        var gles = GpuDeviceLimits.downlevelWebGL2
        gles.minStorageBufferOffsetAlignment = 512
        let native = GpuLimits.baseline(adapter: gles)
        #expect(native.maxUniformBufferBindingSize == 16_384)
        #expect(native.maxStorageBufferBindingSize == 0)
        #expect(native.maxStorageTexturesPerShaderStage == 0)
        #expect(native.maxComputeWorkgroupStorageSize == 0)
        #expect(native.maxVertexBufferArrayStride == 255)
        #expect(native.minStorageBufferOffsetAlignment == 512)
        #expect(native.checkLimits(gles))
        for target in [GpuLimits.Target.webGL2, .webGPU] {
            let base = GpuLimits.baseline(adapter: desktop, target: target)
            let raised = GpuLimits.applyWith(baseline: base, adapter: desktop) { _, limits in
                limits.maxTextureArrayLayers = .max
                limits.maxColorAttachments = 16
                limits.minUniformBufferOffsetAlignment = 100
            }
            #expect(raised.maxTextureArrayLayers == 2048)
            #expect(raised.maxColorAttachments == desktop.maxColorAttachments)
            #expect(raised.minUniformBufferOffsetAlignment == 64)
            #expect(raised.checkLimits(desktop))
        }
    }

    @Test func browserClampsMobileLimitsAndAllowsExplicitLargeBuffers() {
        var mobile = GpuDeviceLimits.defaults
        mobile.maxTextureDimension2D = 4096
        mobile.maxStorageBuffersPerShaderStage = 4
        mobile.maxUniformBufferBindingSize = 16_384
        mobile.maxInterStageShaderVariables = 12
        mobile.maxColorAttachments = 4
        mobile.maxComputeWorkgroupStorageSize = 8192
        mobile.maxBufferSize = 128 << 20
        mobile.maxStorageBufferBindingSize = 64 << 20
        mobile.minUniformBufferOffsetAlignment = 512
        mobile.minStorageBufferOffsetAlignment = 512
        let small = GpuLimits.baseline(adapter: mobile, target: .webGPU)
        #expect(small == mobile && small.checkLimits(mobile))

        let caps = desktop
        let base = GpuLimits.baseline(adapter: caps, target: .webGPU)
        #expect(base.maxBufferSize == 256 << 20)
        #expect(base.maxStorageBufferBindingSize == base.maxBufferSize)
        #expect(base.minStorageBufferOffsetAlignment == caps.minStorageBufferOffsetAlignment)
        let raised = GpuLimits.applyWith(baseline: base, adapter: caps) { adapter, limits in
            limits.maxBufferSize = adapter.maxBufferSize
            limits.maxStorageBufferBindingSize = adapter.maxStorageBufferBindingSize
        }
        #expect(raised.maxBufferSize == caps.maxBufferSize)
        #expect(raised.maxStorageBufferBindingSize == caps.maxStorageBufferBindingSize)
        #expect(raised.checkLimits(caps))
    }

    @Test func browserNegotiatesOnlySupportedKeysAndPreservesWideBuffers() throws {
        let policy = GpuLimits.Store()
        let capabilities: [String: UInt64] = ["maxTextureArrayLayers": 2048, "maxTextureDimension2D": 16_384,
                                              "maxBufferSize": 1 << 34, "unknownFutureLimit": 5]
        let input = try JSONEncoder().encode(capabilities)
        let empty = try GpuLimits.webRequest(input, policy: policy)
        #expect(empty == nil)
        policy.set { adapter, limits in
            limits.maxTextureArrayLayers = adapter.maxTextureArrayLayers / 2
            limits.maxBufferSize = adapter.maxBufferSize
        }
        let raw = try GpuLimits.webRequest(input, policy: policy)
        let result = try JSONDecoder().decode([String: UInt64].self, from: #require(raw))
        #expect(result == ["maxTextureArrayLayers": 1024, "maxTextureDimension2D": 16_384, "maxBufferSize": 1 << 34])
    }

    @Test func cacheEnvironmentAndUnchangedPoliciesPreservePrewarming() {
        let policy = GpuStartupPolicy()
        var seen: [GpuExperimentalFeatures] = []
        for value in [GpuExperimentalFeatures.disabled, .enabled, .enabled, .disabled] {
            policy.chooseExperimental(value) { seen.append(policy.features) }
        }
        #expect(seen == [.enabled, .disabled])
        var cacheCalls = 0
        for value in ["1", " yes ", "TRUE", "On", "0", " no ", "False", "Off"] {
            policy.chooseCache(!policy.pipelineCache, env: value) { cacheCalls += 1 }
        }
        #expect(cacheCalls == 0)
        policy.chooseCache(false, env: nil) { cacheCalls += 1 }
        policy.chooseCache(false, env: nil) { cacheCalls += 1 }
        #expect(cacheCalls == 1)
        var backendCalls = 0
        policy.chooseBackend(.webGpu, env: "metal") { backendCalls += 1 }
        #expect(backendCalls == 0)
        policy.chooseBackend(.metal, env: nil) { backendCalls += 1 }
        #expect(backendCalls == 1)
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @Test @MainActor func nativeGLDeviceUsesTheCurrentContextLimits() throws {
        try withTestGLTarget { renderer, _ in
            let caps = renderer.adapterLimits, required = renderer.gpuLimits
            #expect(caps.maxTextureDimension2D >= 2048)
            #expect(caps.maxTextureArrayLayers >= 256)
            #expect(caps.maxUniformBufferBindingSize >= 16_384)
            #expect(caps.maxVertexAttributes >= 16 && caps.maxColorAttachments >= 4)
            #expect(required.maxTextureDimension2D == caps.maxTextureDimension2D)
            #expect(required.minUniformBufferOffsetAlignment == caps.minUniformBufferOffsetAlignment)
            #expect(required.checkLimits(caps))
        }
    }
    #endif
}
